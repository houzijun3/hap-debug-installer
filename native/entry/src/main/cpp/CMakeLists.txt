cmake_minimum_required(VERSION 3.18)
project(qingqi_hap_core LANGUAGES C CXX)
add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../../../../third_party/archive" "${CMAKE_CURRENT_BINARY_DIR}/archive-codecs")

find_program(QINGQI_CARGO cargo REQUIRED)
# The Windows SDK only ships the target-specific driver as a shell script.
# Use the NDK compilers directly. cc-rs wants literal executable paths and
# shell-escaped flags, including when the SDK path contains spaces.
get_filename_component(QINGQI_COMPILER_DIR "${CMAKE_CXX_COMPILER}" DIRECTORY)
get_filename_component(QINGQI_SYSROOT "${QINGQI_COMPILER_DIR}/../../sysroot" ABSOLUTE)
set(QINGQI_FLAGS "--target=aarch64-linux-ohos --sysroot=\"${QINGQI_SYSROOT}\" -D__MUSL__")
# jks also builds a shared library. Cargo uses ASCII unit separators so
# paths containing spaces reach clang as a single argument.
string(ASCII 31 QINGQI_SEP)
set(QINGQI_LINK_FLAGS "-Clink-arg=--target=aarch64-linux-ohos${QINGQI_SEP}-Clink-arg=--sysroot=${QINGQI_SYSROOT}")
set(QINGQI_RUST_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../../rust_signer")
set(QINGQI_RUST_TARGET_DIR "${QINGQI_RUST_DIR}/target")
if(DEFINED ENV{CARGO_TARGET_DIR})
  set(QINGQI_RUST_TARGET_DIR "$ENV{CARGO_TARGET_DIR}")
endif()
set(QINGQI_RUST_LIB "${QINGQI_RUST_TARGET_DIR}/aarch64-unknown-linux-ohos/release/libqingqi_signer_bridge.a")
# Cargo owns the dependency graph (including path crates and build scripts).
# Run its incremental check whenever Ninja builds; do not hand-maintain a subset.
add_custom_target(qingqi_rust_signer
  BYPRODUCTS "${QINGQI_RUST_LIB}"
  COMMAND "${CMAKE_COMMAND}" -E env
    "CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER=${CMAKE_C_COMPILER}"
    "CARGO_ENCODED_RUSTFLAGS=${QINGQI_LINK_FLAGS}"
    "CC_SHELL_ESCAPED_FLAGS=1"
    "CC_aarch64_unknown_linux_ohos=${CMAKE_C_COMPILER}"
    "CXX_aarch64_unknown_linux_ohos=${CMAKE_CXX_COMPILER}"
    "AR_aarch64_unknown_linux_ohos=${CMAKE_AR}"
    "CFLAGS_aarch64_unknown_linux_ohos=${QINGQI_FLAGS}"
    "CXXFLAGS_aarch64_unknown_linux_ohos=${QINGQI_FLAGS}"
    "${QINGQI_CARGO}" build --release --locked --target aarch64-unknown-linux-ohos
  WORKING_DIRECTORY "${QINGQI_RUST_DIR}"
  VERBATIM)

add_library(hap_core SHARED
  hap_core/zip_reader.cpp
  hap_core/install_archive.cpp
  hap_core/signing_block.cpp
  hap_core/resume_pacing.cpp
  hap_core/napi_bridge.cpp)
add_dependencies(hap_core qingqi_rust_signer)
target_compile_features(hap_core PRIVATE cxx_std_17)
target_compile_options(hap_core PRIVATE -Wall -Wextra -ffunction-sections -fdata-sections)
set_target_properties(hap_core PROPERTIES
  C_VISIBILITY_PRESET hidden
  CXX_VISIBILITY_PRESET hidden
  VISIBILITY_INLINES_HIDDEN ON)
# NAPI registers through its constructor. Static Rust/archive symbols are
# implementation details, so they must not keep unused dependency code alive.
target_link_options(hap_core PRIVATE -Wl,--gc-sections -Wl,--exclude-libs,ALL)
# Keep debugging builds symbolized. Public HAPs expose only the native module
# registration ABI; JavaScript methods register via descriptors, not ELF exports.
set(QINGQI_NATIVE_EXPORTS "${CMAKE_CURRENT_SOURCE_DIR}/hap_core.exports.map")
set_property(TARGET hap_core APPEND PROPERTY LINK_DEPENDS "${QINGQI_NATIVE_EXPORTS}")
target_link_options(hap_core PRIVATE
  "$<$<CONFIG:Release>:-Wl,--version-script,${QINGQI_NATIVE_EXPORTS}>"
  "$<$<CONFIG:Release>:-Wl,--strip-all>")
if(CMAKE_CXX_COMPILER_ID MATCHES "Clang")
  # Rust already performs ThinLTO before producing its static archive. Apply
  # the same optimization to our C++ objects without changing unwind behavior.
  target_compile_options(hap_core PRIVATE "$<$<CONFIG:Release>:-flto=thin>")
  target_link_options(hap_core PRIVATE "$<$<CONFIG:Release>:-flto=thin>")
endif()
target_link_libraries(hap_core PRIVATE "${QINGQI_RUST_LIB}" libace_napi.z.so libnative_display_soloist.so z archive_static)
