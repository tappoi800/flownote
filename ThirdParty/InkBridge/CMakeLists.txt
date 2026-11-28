# Builds FlowNote's C bridge to Google's Ink Stroke Modeler as a static library.
# CI builds it for iOS (device and simulator) with scripts/ci/build_ink.sh and packs the
# result into build/ink/FlowNoteInk.xcframework, which the Xcode project links.
cmake_minimum_required(VERSION 3.19)
project(FlowNoteInkBridge LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(INK_STROKE_MODELER_BUILD_TESTING OFF CACHE BOOL "" FORCE)
set(INK_STROKE_MODELER_ENABLE_INSTALL OFF CACHE BOOL "" FORCE)
set(ABSL_BUILD_TESTING OFF CACHE BOOL "" FORCE)

include(FetchContent)
FetchContent_Declare(
  ink_stroke_modeler
  GIT_REPOSITORY https://github.com/google/ink-stroke-modeler.git
  GIT_TAG        f2388813b0b25bc3e33d143d369a8367ab2e30c8
)
FetchContent_MakeAvailable(ink_stroke_modeler)

add_library(flownote_ink STATIC fn_ink.cc)
target_include_directories(flownote_ink
  PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include
  PRIVATE ${ink_stroke_modeler_SOURCE_DIR})
target_link_libraries(flownote_ink PUBLIC InkStrokeModeler::stroke_modeler)
