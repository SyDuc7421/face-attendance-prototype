// Smallest slice of the ONNX Runtime C API the app needs: one float input, all outputs as floats.
#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct OrtShimSession OrtShimSession;

typedef struct {
    float *data;   // malloc'ed copy, release with ortshim_free_outputs
    size_t count;
} OrtShimOutput;

// `coreml` non-zero appends the CoreML provider. Returns NULL and fills `error` on failure.
OrtShimSession *ortshim_open(const char *model_path, int coreml, char *error, size_t error_len);
void ortshim_close(OrtShimSession *session);
size_t ortshim_output_count(const OrtShimSession *session);
// Runs the model; `outputs` must hold ortshim_output_count entries. Returns 0 on success.
int ortshim_run(OrtShimSession *session, const float *input, size_t input_count,
                const int64_t *shape, size_t rank, OrtShimOutput *outputs, char *error, size_t error_len);
void ortshim_free_outputs(OrtShimOutput *outputs, size_t count);
