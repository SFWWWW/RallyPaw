cmake_minimum_required(VERSION 3.18.1)
project(badminton_native_core LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

option(USE_ONNXRUNTIME "Link ONNX Runtime C API when SDK path is provided" OFF)
set(ONNXRUNTIME_ROOT "" CACHE PATH "Path to ONNX Runtime Mobile SDK root")

add_library(badminton_native SHARED
    src/badminton_native_api.cpp
)

target_include_directories(badminton_native PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include
)

target_compile_definitions(badminton_native PRIVATE DART_SHARED_LIB)

if(USE_ONNXRUNTIME AND EXISTS "${ONNXRUNTIME_ROOT}/include/onnxruntime_c_api.h")
    message(STATUS "Good-Badminton Native: Linking ONNX Runtime from ${ONNXRUNTIME_ROOT}")
    target_compile_definitions(badminton_native PRIVATE GOOD_BADMINTON_HAS_ORT=1)
    target_include_directories(badminton_native PRIVATE "${ONNXRUNTIME_ROOT}/include")
    find_library(ORT_LIB NAMES onnxruntime PATHS "${ONNXRUNTIME_ROOT}/lib" "${ONNXRUNTIME_ROOT}/jni/${ANDROID_ABI}")
    if(ORT_LIB)
        target_link_libraries(badminton_native PRIVATE ${ORT_LIB})
    endif()
endif()
