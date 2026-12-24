/*
 * tranc/rnnoise/rnn.c walks the weight matrices in another order than RNNoise v0.1.1 (faster, SSE).
 * The stock loops are kept here, and both must give the same bits for the real model, layer by layer,
 * over many random inputs with the GRU state carried along. Built and run by tests/test-rnnoise.sh.
 */
#include <stdio.h>
#include <string.h>
#include "../../tranc/rnnoise/rnn.c"

extern const struct RNNModel rnnoise_model_orig;

/* ---- RNNoise v0.1.1, unchanged ---- */
static float stock_act(int a, float x)
{
	return a == ACTIVATION_SIGMOID ? sigmoid_approx(x) : a == ACTIVATION_TANH ? tansig_approx(x) : relu(x);
}

static void stock_dense(const DenseLayer *l, float *output, const float *input)
{
	int i, j, M = l->nb_inputs, N = l->nb_neurons, stride = N;
	for (i = 0; i < N; i++) {
		float sum = l->bias[i];
		for (j = 0; j < M; j++)
			sum += l->input_weights[j*stride + i]*input[j];
		output[i] = WEIGHTS_SCALE*sum;
	}
	for (i = 0; i < N; i++)
		output[i] = stock_act(l->activation, output[i]);
}

static void stock_gru(const GRULayer *gru, float *state, const float *input)
{
	int i, j, M = gru->nb_inputs, N = gru->nb_neurons, stride = 3*N;
	float z[MAX_NEURONS], r[MAX_NEURONS], h[MAX_NEURONS];
	for (i = 0; i < N; i++) {
		float sum = gru->bias[i];
		for (j = 0; j < M; j++)
			sum += gru->input_weights[j*stride + i]*input[j];
		for (j = 0; j < N; j++)
			sum += gru->recurrent_weights[j*stride + i]*state[j];
		z[i] = sigmoid_approx(WEIGHTS_SCALE*sum);
	}
	for (i = 0; i < N; i++) {
		float sum = gru->bias[N + i];
		for (j = 0; j < M; j++)
			sum += gru->input_weights[N + j*stride + i]*input[j];
		for (j = 0; j < N; j++)
			sum += gru->recurrent_weights[N + j*stride + i]*state[j];
		r[i] = sigmoid_approx(WEIGHTS_SCALE*sum);
	}
	for (i = 0; i < N; i++) {
		float sum = gru->bias[2*N + i];
		for (j = 0; j < M; j++)
			sum += gru->input_weights[2*N + j*stride + i]*input[j];
		for (j = 0; j < N; j++)
			sum += gru->recurrent_weights[2*N + j*stride + i]*state[j]*r[j];
		sum = stock_act(gru->activation, WEIGHTS_SCALE*sum);
		h[i] = z[i]*state[i] + (1-z[i])*sum;
	}
	for (i = 0; i < N; i++)
		state[i] = h[i];
}

static unsigned seed = 1;
static float rnd(float amp)
{
	seed = seed * 1103515245u + 12345u;
	return amp * ((float)((seed >> 8) & 0xFFFF) / 32768.0f - 1.0f);
}

static int failed;
static void report(const char *name, int same, double activity)
{
	int ok = same && activity > 0;		/* all-zero outputs would prove nothing */
	printf("%s %s: %s\n", ok ? "ok   " : "FAIL ", name, same ? "same bits as the stock loops" : "DIFFERENT");
	failed |= !ok;
}

static void dense(const char *name, const DenseLayer *l)
{
	float in[3*MAX_NEURONS], a[MAX_NEURONS], b[MAX_NEURONS];
	int same = 1; double act = 0;
	for (int t = 0; t < 2000; t++) {
		for (int j = 0; j < l->nb_inputs; j++)
			in[j] = t % 50 == 0 ? 0.0f : rnd(t % 3 == 0 ? 10.0f : 1.0f);
		compute_dense(l, a, in);
		stock_dense(l, b, in);
		same = same && !memcmp(a, b, sizeof(float) * (size_t)l->nb_neurons);
		act += a[0] != 0;
	}
	report(name, same, act);
}

static void gru(const char *name, const GRULayer *g)
{
	float in[3*MAX_NEURONS], a[MAX_NEURONS] = {0}, b[MAX_NEURONS] = {0};
	int same = 1; double act = 0;
	for (int t = 0; t < 1000; t++) {
		for (int j = 0; j < g->nb_inputs; j++)
			in[j] = t % 50 == 0 ? 0.0f : rnd(t % 3 == 0 ? 10.0f : 1.0f);
		compute_gru(g, a, in);
		stock_gru(g, b, in);
		same = same && !memcmp(a, b, sizeof(float) * (size_t)g->nb_neurons);
		act += a[0] != 0;
	}
	report(name, same, act);
}

int main(void)
{
	const struct RNNModel *m = &rnnoise_model_orig;
	dense("input_dense", m->input_dense);
	gru("vad_gru", m->vad_gru);
	dense("vad_output", m->vad_output);
	gru("noise_gru", m->noise_gru);
	gru("denoise_gru", m->denoise_gru);
	dense("denoise_output", m->denoise_output);
	return failed;
}
