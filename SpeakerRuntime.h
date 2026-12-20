#pragma once
#include <dlfcn.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// Minimal subset of the sherpa-onnx 2.0.4 C ABI. Load only after opt-in.
typedef struct { const char *model; int32_t threads, debug; const char *provider; } FlickConfig;
typedef struct {
    void *lib;
    const void *model;
    int32_t dim;
    const void *(*open)(const FlickConfig *);
    void (*close)(const void *);
    int32_t (*dimension)(const void *);
    const void *(*stream)(const void *);
    void (*feed)(const void *,int32_t,const float *,int32_t);
    void (*finish)(const void *);
    int32_t (*ready)(const void *,const void *);
    const float *(*embed)(const void *,const void *);
    void (*release)(const float *);
    void (*destroy)(const void *);
} FlickMatcher;
static inline void flick_free(FlickMatcher *m) {
    if (!m) return;
    if (m->model) m->close(m->model);
    if (m->lib) dlclose(m->lib);
    free(m);
}
static inline FlickMatcher *flick_open(const char *lib, const char *model) {
    FlickMatcher *m=(FlickMatcher*)calloc(1,sizeof(FlickMatcher));
    if (!m) return NULL;
    if (!(m->lib=dlopen(lib,RTLD_LOCAL|RTLD_NOW))) goto fail;
#define BIND(field,suffix) if (!(m->field=(__typeof__(m->field))dlsym(m->lib,"SherpaOnnx" #suffix))) goto fail
    BIND(open,CreateSpeakerEmbeddingExtractor);
    BIND(close,DestroySpeakerEmbeddingExtractor);
    BIND(dimension,SpeakerEmbeddingExtractorDim);
    BIND(stream,SpeakerEmbeddingExtractorCreateStream);
    BIND(feed,OnlineStreamAcceptWaveform);
    BIND(finish,OnlineStreamInputFinished);
    BIND(ready,SpeakerEmbeddingExtractorIsReady);
    BIND(embed,SpeakerEmbeddingExtractorComputeEmbedding);
    BIND(release,SpeakerEmbeddingExtractorDestroyEmbedding);
    BIND(destroy,DestroyOnlineStream);
#undef BIND
    FlickConfig config={model,1,0,"cpu"};
    m->model=m->open(&config);
    if (!m->model || (m->dim=m->dimension(m->model))<1 || m->dim>4096) goto fail;
    return m;
fail: flick_free(m);return NULL;
}
static inline int flick_embed(FlickMatcher *m,const float *x,int32_t n,float *out) {
    const void *s=m->stream(m->model);
    if (!s) return 0;
    m->feed(s,16000,x,n);m->finish(s);
    const float *v=m->ready(m->model,s)?m->embed(m->model,s):NULL;
    if (v) { memcpy(out,v,sizeof(float)*m->dim);m->release(v); }
    m->destroy(s);
    return v!=NULL;
}
