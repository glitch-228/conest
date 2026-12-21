cmake_minimum_required(VERSION 3.20)
project(WindowsFocusControls LANGUAGES CXX)
if(NOT WIN32 OR NOT MSVC)
  message(FATAL_ERROR "Requires the hosted Windows MSVC toolchain")
endif()
foreach(subject original guarded)
  add_executable(${subject} focus.cpp)
  target_compile_features(${subject} PRIVATE cxx_std_17)
  target_compile_definitions(${subject} PRIVATE UNICODE _UNICODE NOMINMAX
      BASELINE=$<STREQUAL:${subject},original>)
  target_include_directories(${subject} PRIVATE
      "${SAMPLES}/${subject}" "${SAMPLES}" "${CMAKE_CURRENT_SOURCE_DIR}/../../windows/runner")
  target_link_libraries(${subject} PRIVATE dwmapi user32 advapi32)
endforeach()
