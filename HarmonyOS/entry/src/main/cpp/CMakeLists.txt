cmake_minimum_required(VERSION 3.5.0)
project(xboxpad_ohos)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})
set(RUSTCORE_INCLUDE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../RustCore/include")
set(RUSTCORE_LIB_PATH "${CMAKE_CURRENT_SOURCE_DIR}/libs/${OHOS_ARCH}/libxboxpad_nano.a")

if(NOT EXISTS "${RUSTCORE_LIB_PATH}")
    message(FATAL_ERROR
        "Missing prebuilt RustCore library for ${OHOS_ARCH}: ${RUSTCORE_LIB_PATH}\n"
        "Please build RustCore for HarmonyOS first by running:\n"
        "  ./scripts/build-rust-ohos.sh\n"
    )
endif()

include_directories(
    ${NATIVERENDER_ROOT_PATH}
    ${RUSTCORE_INCLUDE_DIR}
)

add_library(xboxpad_ohos SHARED
    gpu_renderer.cpp
    video_decoder.cpp
    audio_engine.cpp
    gamepad_native.cpp
    xboxpad_napi.cpp
)

add_library(xboxpad_nano STATIC IMPORTED)
set_target_properties(xboxpad_nano PROPERTIES
    IMPORTED_LOCATION "${RUSTCORE_LIB_PATH}"
)

target_link_libraries(xboxpad_ohos PUBLIC
    xboxpad_nano
    libace_napi.z.so
    libhilog_ndk.z.so
    libnative_window.so
    libnative_image.so
    libnative_vsync.so
    libEGL.so
    libGLESv3.so
    libnative_media_core.so
    libnative_media_codecbase.so
    libnative_media_vdec.so
    libnative_media_acodec.so
    libohaudio.so
    m
    dl
)
