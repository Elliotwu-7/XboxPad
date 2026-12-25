cmake_minimum_required(VERSION 3.22.1)
project(xboxpad_android LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(RUSTCORE_INCLUDE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../RustCore/include")
set(RUSTCORE_LIB_PATH "${CMAKE_CURRENT_SOURCE_DIR}/libs/${ANDROID_ABI}/libxboxpad_nano.a")

if(NOT EXISTS "${RUSTCORE_LIB_PATH}")
    message(FATAL_ERROR
        "Missing prebuilt RustCore library for ${ANDROID_ABI}: ${RUSTCORE_LIB_PATH}\n"
        "Please build RustCore for Android first by running:\n"
        "  ./scripts/build-rust-android.sh\n"
    )
endif()

include_directories(
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${RUSTCORE_INCLUDE_DIR}
)

add_library(xboxpad_android SHARED
    video_decoder.cpp
    audio_engine.cpp
    xboxpad_jni.cpp
)

add_library(xboxpad_nano STATIC IMPORTED)
set_target_properties(xboxpad_nano PROPERTIES
    IMPORTED_LOCATION "${RUSTCORE_LIB_PATH}"
)

target_link_libraries(xboxpad_android
    xboxpad_nano
    log
    android
    mediandk
    aaudio
    m
    dl
)
