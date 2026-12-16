#include "OrtShim.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <onnxruntime/coreml_provider_factory.h>
#include <onnxruntime/onnxruntime_c_api.h>

#define MAX_OUTPUTS 16

struct OrtShimSession {
    OrtEnv *env;
    OrtSession *session;
    OrtMemoryInfo *memory;
    char *input_name;
    char *output_names[MAX_OUTPUTS];
    size_t output_count;
};

static const OrtApi *api(void) { return OrtGetApiBase()->GetApi(ORT_API_VERSION); }

// Records and releases an ONNX Runtime status; returns non-zero if it was an error.
static int failed(OrtStatus *status, char *error, size_t error_len) {
    if (!status) return 0;
    snprintf(error, error_len, "%s", api()->GetErrorMessage(status));
    api()->ReleaseStatus(status);
    return 1;
}

#define CHECK(call) do { if (failed((call), error, error_len)) goto fail; } while (0)

OrtShimSession *ortshim_open(const char *model_path, int coreml, char *error, size_t error_len) {
    OrtShimSession *s = calloc(1, sizeof *s);
    OrtSessionOptions *options = NULL;
    OrtAllocator *allocator = NULL;

    CHECK(api()->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "facecore", &s->env));
    CHECK(api()->CreateSessionOptions(&options));
    CHECK(api()->SetIntraOpNumThreads(options, 2));
    if (coreml) CHECK(OrtSessionOptionsAppendExecutionProvider_CoreML(options, 0));
    CHECK(api()->CreateSession(s->env, model_path, options, &s->session));
    CHECK(api()->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &s->memory));
    CHECK(api()->GetAllocatorWithDefaultOptions(&allocator));
    CHECK(api()->SessionGetInputName(s->session, 0, allocator, &s->input_name));
    CHECK(api()->SessionGetOutputCount(s->session, &s->output_count));
    if (s->output_count > MAX_OUTPUTS) {
        snprintf(error, error_len, "model has too many outputs");
        goto fail;
    }
    for (size_t i = 0; i < s->output_count; i++)
        CHECK(api()->SessionGetOutputName(s->session, i, allocator, &s->output_names[i]));
    api()->ReleaseSessionOptions(options);
    return s;

fail:
    if (options) api()->ReleaseSessionOptions(options);
    ortshim_close(s);
    return NULL;
}

void ortshim_close(OrtShimSession *s) {
    if (!s) return;
    OrtAllocator *allocator = NULL;
    OrtStatus *status = api()->GetAllocatorWithDefaultOptions(&allocator);
    if (status) {
        api()->ReleaseStatus(status);
    } else {
        if (s->input_name) allocator->Free(allocator, s->input_name);
        for (size_t i = 0; i < MAX_OUTPUTS; i++)
            if (s->output_names[i]) allocator->Free(allocator, s->output_names[i]);
    }
    if (s->memory) api()->ReleaseMemoryInfo(s->memory);
    if (s->session) api()->ReleaseSession(s->session);
    if (s->env) api()->ReleaseEnv(s->env);
    free(s);
}

size_t ortshim_output_count(const OrtShimSession *s) { return s->output_count; }

int ortshim_run(OrtShimSession *s, const float *input, size_t input_count,
                const int64_t *shape, size_t rank, OrtShimOutput *outputs, char *error, size_t error_len) {
    OrtValue *in = NULL;
    OrtValue *out[MAX_OUTPUTS] = {NULL};
    OrtTensorTypeAndShapeInfo *info = NULL;
    int result = 1;
    memset(outputs, 0, s->output_count * sizeof *outputs);

    CHECK(api()->CreateTensorWithDataAsOrtValue(s->memory, (void *)input, input_count * sizeof *input,
                                                shape, rank, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in));
    const char *input_names[] = {s->input_name};
    CHECK(api()->Run(s->session, NULL, input_names, (const OrtValue *const *)&in, 1,
                     (const char *const *)s->output_names, s->output_count, out));
    for (size_t i = 0; i < s->output_count; i++) {
        float *data = NULL;
        size_t count = 0;
        CHECK(api()->GetTensorTypeAndShape(out[i], &info));
        CHECK(api()->GetTensorShapeElementCount(info, &count));
        api()->ReleaseTensorTypeAndShapeInfo(info);
        info = NULL;
        CHECK(api()->GetTensorMutableData(out[i], (void **)&data));
        outputs[i].data = malloc(count * sizeof *data);
        memcpy(outputs[i].data, data, count * sizeof *data);
        outputs[i].count = count;
    }
    result = 0;

fail:
    if (info) api()->ReleaseTensorTypeAndShapeInfo(info);
    if (in) api()->ReleaseValue(in);
    for (size_t i = 0; i < s->output_count; i++)
        if (out[i]) api()->ReleaseValue(out[i]);
    if (result) ortshim_free_outputs(outputs, s->output_count);
    return result;
}

void ortshim_free_outputs(OrtShimOutput *outputs, size_t count) {
    for (size_t i = 0; i < count; i++) {
        free(outputs[i].data);
        outputs[i] = (OrtShimOutput){NULL, 0};
    }
}
