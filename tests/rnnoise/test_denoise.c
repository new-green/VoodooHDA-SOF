/*
 * The kernel wrapper around RNNoise (tranc/rnnoise/denoise.c, rnnk_*): what is left of the noise with a gain
 * floor, and what survives a jump in the input. Built and run by tests/test-rnnoise.sh.
 */
#include <stdio.h>
#include <string.h>
#include "../../tranc/rnnoise/rnnoise_kern.h"

static unsigned seed = 1;
static float noise(float level)		/* mostly low frequencies, like a room */
{
	static float y;
	seed = seed * 1664525u + 1013904223u;
	y = 0.9f * y + ((int)(seed >> 16) - 32768) / 32768.0f * level;
	return y;
}

int main(void)
{
	static float in[200][RNNK_FRAME], out[RNNK_FRAME];
	int i, k, failed = 0;
	double err = 0, sig = 0, peak = 0;

	/* floor 1 = no reduction: noise must come out as it went in, one frame later, not through the pitch filter */
	if (rnnk_init(1.0f) != 0)
		return puts("FAIL  rnnk_init"), 1;
	for (k = 0; k < 200; k++) {
		for (i = 0; i < RNNK_FRAME; i++)
			in[k][i] = noise(300);
		rnnk_process(out, in[k]);
		for (i = 0; k > 20 && i < RNNK_FRAME; i++) {
			double d = out[i] - in[k - 1][i];
			err += d * d;
			sig += (double)in[k - 1][i] * in[k - 1][i];
		}
	}
	/* 0.08 now, 0.39 when the gains were floored instead of filling up with the input */
	printf("%s  residual noise is the input, not a filtered copy (error %.2f of the signal)\n",
	       err < 0.15 * sig ? "ok  " : (failed = 1, "FAIL"), err / sig);

	/* after a flush, digital silence gives digital silence: nothing from before the jump */
	rnnk_set_floor(0.1f);
	rnnk_flush();
	for (k = 0; k < 4; k++) {
		memset(in[0], 0, sizeof in[0]);
		rnnk_process(out, in[0]);
		for (i = 0; i < RNNK_FRAME; i++)
			peak = out[i] > peak ? out[i] : -out[i] > peak ? -out[i] : peak;
	}
	printf("%s  no old audio after a flush (peak %g)\n", peak == 0 ? "ok  " : (failed = 1, "FAIL"), peak);
	return failed;
}
