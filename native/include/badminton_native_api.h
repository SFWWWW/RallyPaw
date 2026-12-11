#ifndef GOOD_BADMINTON_NATIVE_API_H
#define GOOD_BADMINTON_NATIVE_API_H

#include <stdint.h>

#if defined(_WIN32)
#define GB_EXPORT __declspec(dllexport)
#else
#define GB_EXPORT __attribute__((visibility("default"))) __attribute__((used))
#endif

#ifdef __cplusplus
extern "C" {
#endif

/// Provider preference: 0 = auto, 1 = cpu, 2 = gpu/npu (NNAPI/CoreML/Metal/QNN)
GB_EXPORT int32_t gb_ort_is_available(void);

/// Create an ONNX Runtime session from a local model file path. Returns handle (>0) or <=0 on error.
GB_EXPORT int64_t gb_ort_create_session(const char* model_path, int32_t provider_pref);

/// Run single-input single-output float32 inference (e.g., YOLO11-Pose / YOLO11-Ball).
/// Returns number of float elements written to output_data, or negative error code.
GB_EXPORT int32_t gb_ort_run_single(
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
);

/// Release session handle and free native memory.
GB_EXPORT void gb_ort_release_session(int64_t session_handle);

/// Fast native Homography projection for batch points: src_xy (N*2) -> dst_xy (N*2).
GB_EXPORT void gb_project_points(
    const double* homography_3x3,
    const double* src_xy,
    double* dst_xy,
    int32_t count
);

#ifdef __cplusplus
}
#endif

#endif  // GOOD_BADMINTON_NATIVE_API_H
