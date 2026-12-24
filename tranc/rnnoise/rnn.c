/* Copyright (c) 2008-2011 Octasic Inc.
                 2012-2017 Jean-Marc Valin */
/*
   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions
   are met:

   - Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.

   - Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
   ``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
   LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
   A PARTICULAR PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE FOUNDATION OR
   CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
   EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
   PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
   PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
   LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
   NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
   SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
*/

#ifdef HAVE_CONFIG_H
#include "config.h"
#endif

#include "rnn_kern.h"
#include "opus_types.h"
#include "common.h"
#include "arch.h"
#include "tansig_table.h"
#include "rnn.h"
#include "rnn_data.h"

static OPUS_INLINE float tansig_approx(float x)
{
    int i;
    float y, dy;
    float sign=1;
    /* Tests are reversed to catch NaNs */
    if (!(x<8))
        return 1;
    if (!(x>-8))
        return -1;
#ifndef FIXED_POINT
    /* Another check in case of -ffast-math */
    if (celt_isnan(x))
       return 0;
#endif
    if (x<0)
    {
       x=-x;
       sign=-1;
    }
    i = (int)floor(.5f+25*x);
    x -= .04f*i;
    y = tansig_table[i];
    dy = 1-y*y;
    y = y + x*dy*(1 - y*x);
    return sign*y;
}

static OPUS_INLINE float sigmoid_approx(float x)
{
   return .5 + .5*tansig_approx(.5*x);
}

static OPUS_INLINE float relu(float x)
{
   return x < 0 ? 0 : x;
}

/*
 * Kernel port: the weights are stored input-major (all neurons of input j next to each other), but
 * the stock loops walked them neuron by neuron, one cache line per weight. Here every input is
 * added to all neurons at once, which the compiler turns into SSE. Each neuron still adds the same
 * products in the same order, so the result is bit-identical (tests/test-rnnoise.sh).
 */
static OPUS_INLINE void add_input(float *__restrict sum, const rnn_weight *__restrict w, float x, int n)
{
   int i;
   for (i=0;i<n;i++)
      sum[i] += w[i]*x;
}

static void compute_dense(const DenseLayer *layer, float *output, const float *input)
{
   int i, j;
   int N, M;
   static float sum[MAX_NEURONS];
   M = layer->nb_inputs;
   N = layer->nb_neurons;
   for (i=0;i<N;i++)
      sum[i] = layer->bias[i];
   for (j=0;j<M;j++)
      add_input(sum, layer->input_weights + j*N, input[j], N);
   for (i=0;i<N;i++)
      output[i] = WEIGHTS_SCALE*sum[i];
   if (layer->activation == ACTIVATION_SIGMOID) {
      for (i=0;i<N;i++)
         output[i] = sigmoid_approx(output[i]);
   } else if (layer->activation == ACTIVATION_TANH) {
      for (i=0;i<N;i++)
         output[i] = tansig_approx(output[i]);
   } else if (layer->activation == ACTIVATION_RELU) {
      for (i=0;i<N;i++)
         output[i] = relu(output[i]);
   } else {
     *(int*)0=0;
   }
}

static void compute_gru(const GRULayer *gru, float *state, const float *input)
{
   int i, j;
   int N, M;
   int stride;
   /* [0,N) update gate, [N,2N) reset gate, [2N,3N) output: the layout of the weights */
   static float sum[3*MAX_NEURONS];
   static float z[MAX_NEURONS];
   static float r[MAX_NEURONS];
   float *h = sum + 2*gru->nb_neurons;
   M = gru->nb_inputs;
   N = gru->nb_neurons;
   stride = 3*N;
   for (i=0;i<stride;i++)
      sum[i] = gru->bias[i];
   for (j=0;j<M;j++)
      add_input(sum, gru->input_weights + j*stride, input[j], stride);
   for (j=0;j<N;j++)
      add_input(sum, gru->recurrent_weights + j*stride, state[j], 2*N);
   for (i=0;i<N;i++)
   {
      z[i] = sigmoid_approx(WEIGHTS_SCALE*sum[i]);
      r[i] = sigmoid_approx(WEIGHTS_SCALE*sum[N + i]);
   }
   for (j=0;j<N;j++)
   {
      const rnn_weight *__restrict w = gru->recurrent_weights + 2*N + j*stride;
      float *__restrict hs = h;
      float sj = state[j], rj = r[j];
      for (i=0;i<N;i++)
         hs[i] += w[i]*sj*rj;	/* (w*state)*r, as in the stock code: not w*(state*r) */
   }
   for (i=0;i<N;i++)
   {
      float o = WEIGHTS_SCALE*h[i];
      if (gru->activation == ACTIVATION_SIGMOID) o = sigmoid_approx(o);
      else if (gru->activation == ACTIVATION_TANH) o = tansig_approx(o);
      else if (gru->activation == ACTIVATION_RELU) o = relu(o);
      else *(int*)0=0;
      state[i] = z[i]*state[i] + (1-z[i])*o;
   }
}

#define INPUT_SIZE 42

void compute_rnn(RNNState *rnn, float *gains, float *vad, const float *input) {
  int i;
  static float dense_out[MAX_NEURONS];
  static float noise_input[MAX_NEURONS*3];
  static float denoise_input[MAX_NEURONS*3];
  compute_dense(rnn->model->input_dense, dense_out, input);
  compute_gru(rnn->model->vad_gru, rnn->vad_gru_state, dense_out);
  compute_dense(rnn->model->vad_output, vad, rnn->vad_gru_state);
  for (i=0;i<rnn->model->input_dense_size;i++) noise_input[i] = dense_out[i];
  for (i=0;i<rnn->model->vad_gru_size;i++) noise_input[i+rnn->model->input_dense_size] = rnn->vad_gru_state[i];
  for (i=0;i<INPUT_SIZE;i++) noise_input[i+rnn->model->input_dense_size+rnn->model->vad_gru_size] = input[i];
  compute_gru(rnn->model->noise_gru, rnn->noise_gru_state, noise_input);

  for (i=0;i<rnn->model->vad_gru_size;i++) denoise_input[i] = rnn->vad_gru_state[i];
  for (i=0;i<rnn->model->noise_gru_size;i++) denoise_input[i+rnn->model->vad_gru_size] = rnn->noise_gru_state[i];
  for (i=0;i<INPUT_SIZE;i++) denoise_input[i+rnn->model->vad_gru_size+rnn->model->noise_gru_size] = input[i];
  compute_gru(rnn->model->denoise_gru, rnn->denoise_gru_state, denoise_input);
  compute_dense(rnn->model->denoise_output, gains, rnn->denoise_gru_state);
}
