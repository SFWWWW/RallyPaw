#include "badminton_native_api.h"

#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <vector>

#ifdef GOOD_BADMINTON_HAS_ORT
#include <onnxruntime_c_api.h>
#endif

namespace {

#ifdef GOOD_BADMINTON_HAS_ORT
struct OrtSessionHolder {
    OrtSession* session = nullptr;
    OrtSessionOptions* options = nullptr;
};

std::mutex g_mutex;
int64_t g_next_handle = 1;
OrtEnv* g_env = nullptr;
std::unordered_map<int64_t, std::unique_ptr<OrtSessionHolder>> g_sessions;

const OrtApi* get_api() {
    return OrtGetApiBase()->GetApi(ORT_API_VERSION);
}
#endif

}  // namespace

extern "C" {

int32_t gb_ort_is_available(void) {
#ifdef GOOD_BADMINTON_HAS_ORT
    return 1;
#else
    return 0;
#endif
}

int64_t gb_ort_create_session(const char* model_path, int32_t provider_pref) {
#ifdef GOOD_BADMINTON_HAS_ORT
    if (!model_path) return -1;
    std::lock_guard<std::mutex> lock(g_mutex);
    const OrtApi* api = get_api();
    if (!api) return -2;

    if (!g_env) {
        OrtStatus* st = api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "GoodBadminton", &g_env);
        if (st != nullptr) {
            api->ReleaseStatus(st);
            return -3;
        }
    }

    auto holder = std::make_unique<OrtSessionHolder>();
    OrtStatus* st = api->CreateSessionOptions(&holder->options);
    if (st != nullptr) {
        api->ReleaseStatus(st);
        return -4;
    }

    api->SetIntraOpNumThreads(holder->options, 4);
    api->SetSessionGraphOptimizationLevel(holder->options, ORT_ENABLE_ALL);

    // Hardware execution providers (NNAPI / CoreML / CUDA) can be appended here when enabled
    (void)provider_pref;

    st = api->CreateSession(g_env, model_path, holder->options, &holder->session);
    if (st != nullptr) {
        api->ReleaseStatus(st);
        api->ReleaseSessionOptions(holder->options);
        return -5;
    }

    int64_t handle = g_next_handle++;
    g_sessions[handle] = std::move(holder);
    return handle;
#else
    (void)model_path;
    (void)provider_pref;
    return -100;  // Built without ONNX Runtime C SDK
#endif
}

int32_t gb_ort_run_single(
    int64_t session_handle,
    const char* input_name,
    const float* input_data,
    const int64_t* input_shape,
    int32_t input_rank,
    const char* output_name,
    float* output_data,
    int32_t output_capacity,
    int64_t* out_shape,
    int32_t* out_rank
) {
#ifdef GOOD_BADMINTON_HAS_ORT
    std::lock_guard<std::mutex> lock(g_mutex);
    auto it = g_sessions.find(session_handle);
    if (it == g_sessions.end() || !it->second || !it->second->session) {
        return -1;
    }
    const OrtApi* api = get_api();
    OrtMemoryInfo* mem_info = nullptr;
    OrtStatus* st = api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &mem_info);
    if (st != nullptr) {
        api->ReleaseStatus(st);
        return -2;
    }

    size_t elem_count = 1;
    for (int32_t i = 0; i < input_rank; ++i) {
        elem_count *= static_cast<size_t>(input_shape[i]);
    }

    OrtValue* input_tensor = nullptr;
    st = api->CreateTensorWithDataAsOrtValue(
        mem_info,
        const_cast<float*>(input_data),
        elem_count * sizeof(float),
        input_shape,
        static_cast<size_t>(input_rank),
        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
        &input_tensor
    );
    api->ReleaseMemoryInfo(mem_info);
    if (st != nullptr) {
        api->ReleaseStatus(st);
        return -3;
    }

    const char* in_names[] = {input_name};
    const char* out_names[] = {output_name};
    OrtValue* output_tensor = nullptr;
    st = api->Run(
        it->second->session,
        nullptr,
        in_names,
        &input_tensor,
        1,
        out_names,
        1,
        &output_tensor
    );
    api->ReleaseValue(input_tensor);
    if (st != nullptr || !output_tensor) {
        if (st) api->ReleaseStatus(st);
        return -4;
    }

    OrtTensorTypeAndShapeInfo* type_info = nullptr;
    api->GetTensorTypeAndShape(output_tensor, &type_info);
    size_t dim_count = 0;
    api->GetDimensionsCount(type_info, &dim_count);
    std::vector<int64_t> dims(dim_count);
    api->GetDimensions(type_info, dims.data(), dim_count);
    size_t out_elems = 1;
    for (size_t i = 0; i < dim_count; ++i) {
        out_elems *= static_cast<size_t>(dims[i]);
        if (out_shape && i < 8) out_shape[i] = dims[i];
    }
    if (out_rank) *out_rank = static_cast<int32_t>(dim_count);
    api->ReleaseTensorTypeAndShapeInfo(type_info);

    float* raw_out = nullptr;
    api->GetTensorMutableData(output_tensor, reinterpret_cast<void**>(&raw_out));
    int32_t copy_elems = static_cast<int32_t>(out_elems);
    if (copy_elems > output_capacity) {
        api->ReleaseValue(output_tensor);
        return -5;
    }
    std::memcpy(output_data, raw_out, static_cast<size_t>(copy_elems) * sizeof(float));
    api->ReleaseValue(output_tensor);
    return copy_elems;
#else
    (void)session_handle;
    (void)input_name;
    (void)input_data;
    (void)input_shape;
    (void)input_rank;
    (void)output_name;
    (void)output_data;
    (void)output_capacity;
    (void)out_shape;
    (void)out_rank;
    return -100;
#endif
}

void gb_ort_release_session(int64_t session_handle) {
#ifdef GOOD_BADMINTON_HAS_ORT
    std::lock_guard<std::mutex> lock(g_mutex);
    auto it = g_sessions.find(session_handle);
    if (it != g_sessions.end() && it->second) {
        const OrtApi* api = get_api();
        if (it->second->session) api->ReleaseSession(it->second->session);
        if (it->second->options) api->ReleaseSessionOptions(it->second->options);
        g_sessions.erase(it);
    }
#else
    (void)session_handle;
#endif
}

void gb_project_points(
    const double* h,
    const double* src_xy,
    double* dst_xy,
    int32_t count
) {
    if (!h || !src_xy || !dst_xy || count <= 0) return;
    for (int32_t i = 0; i < count; ++i) {
        const double x = src_xy[i * 2];
        const double y = src_xy[i * 2 + 1];
        const double w = h[6] * x + h[7] * y + h[8];
        if (std::fabs(w) < 1e-12) {
            dst_xy[i * 2] = 0.0;
            dst_xy[i * 2 + 1] = 0.0;
        } else {
            dst_xy[i * 2] = (h[0] * x + h[1] * y + h[2]) / w;
            dst_xy[i * 2 + 1] = (h[3] * x + h[4] * y + h[5]) / w;
        }
    }
}

}  // extern "C"
