#
#  CMakeLists.txt
#  LogCast
#
#  Purpose: build the portable C core as a static library and, on request, compile and run
#  the conformance-vector test that keeps it byte-compatible with the other implementations.
#
#  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
#  SPDX-License-Identifier: MIT
#

cmake_minimum_required(VERSION 3.16)
project(logcast C)

option(LOGC_BUILD_TESTS "Build and run the conformance-vector tests" ON)

add_library(logcast STATIC
    src/logc_codec.c
    src/logc_encoder.c
)
add_library(logcast::logcast ALIAS logcast)

target_include_directories(logcast PUBLIC
    $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
    $<INSTALL_INTERFACE:include>
)
target_compile_features(logcast PUBLIC c_std_99)
set_target_properties(logcast PROPERTIES C_EXTENSIONS OFF)

if(MSVC)
    target_compile_options(logcast PRIVATE /W4)
else()
    target_compile_options(logcast PRIVATE -Wall -Wextra)
endif()

# inet_pton and ntohl live in ws2_32 on Windows, and a static library does not record
# that dependency for its consumers.
if(WIN32)
    target_link_libraries(logcast PUBLIC ws2_32)
endif()

include(GNUInstallDirs)
install(TARGETS logcast ARCHIVE DESTINATION ${CMAKE_INSTALL_LIBDIR})
install(DIRECTORY include/ DESTINATION ${CMAKE_INSTALL_INCLUDEDIR})

if(LOGC_BUILD_TESTS)
    enable_testing()
    find_package(Python3 COMPONENTS Interpreter REQUIRED)

    set(vectors_json ${CMAKE_CURRENT_SOURCE_DIR}/../spec/vectors.json)
    set(vectors_txt ${CMAKE_CURRENT_BINARY_DIR}/vectors.txt)
    add_custom_command(
        OUTPUT ${vectors_txt}
        COMMAND ${Python3_EXECUTABLE}
                ${CMAKE_CURRENT_SOURCE_DIR}/tools/generate_vectors.py
                ${vectors_json} ${vectors_txt}
        DEPENDS ${vectors_json} ${CMAKE_CURRENT_SOURCE_DIR}/tools/generate_vectors.py
        COMMENT "Generating the C vector file from spec/vectors.json"
    )
    add_custom_target(logcast_vectors_file DEPENDS ${vectors_txt})

    add_executable(logcast_vectors tests/vectors_test.c)
    add_dependencies(logcast_vectors logcast_vectors_file)
    target_link_libraries(logcast_vectors PRIVATE logcast)
    target_compile_definitions(logcast_vectors PRIVATE LOGC_VECTORS_TXT="${vectors_txt}")
    if(NOT MSVC)
        target_compile_options(logcast_vectors PRIVATE -Wall -Wextra)
    endif()

    add_test(NAME conformance_vectors COMMAND logcast_vectors)
endif()
