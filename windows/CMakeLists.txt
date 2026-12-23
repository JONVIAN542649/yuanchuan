# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(local_file_drop LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "YuanChuan")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd4100 /utf-8)
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the hook/build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)

# Prefer the CI-compiled headless Apollo runtime when APOLLO_RUNTIME_DIR is set;
# local builds without it keep the verified portable archive fallback. Never
# fall back silently when APOLLO_RUNTIME_DIR is explicitly provided.
set(APOLLO_STAGED "${CMAKE_CURRENT_BINARY_DIR}/apollo-runtime-staged")
file(REMOVE_RECURSE "${APOLLO_STAGED}")
file(MAKE_DIRECTORY "${APOLLO_STAGED}")
if(DEFINED ENV{APOLLO_RUNTIME_DIR} AND NOT "$ENV{APOLLO_RUNTIME_DIR}" STREQUAL "")
  file(TO_CMAKE_PATH "$ENV{APOLLO_RUNTIME_DIR}" APOLLO_RUNTIME_SOURCE)
  if(NOT IS_DIRECTORY "${APOLLO_RUNTIME_SOURCE}")
    message(FATAL_ERROR "APOLLO_RUNTIME_DIR is not a directory: ${APOLLO_RUNTIME_SOURCE}")
  endif()
  # Allow either the runtime root or an extracted archive with one wrapper dir.
  if(NOT EXISTS "${APOLLO_RUNTIME_SOURCE}/sunshine.exe")
    file(GLOB APOLLO_RUNTIME_CHILDREN LIST_DIRECTORIES true "${APOLLO_RUNTIME_SOURCE}/*")
    set(APOLLO_RUNTIME_NESTED "")
    foreach(candidate IN LISTS APOLLO_RUNTIME_CHILDREN)
      if(IS_DIRECTORY "${candidate}" AND EXISTS "${candidate}/sunshine.exe")
        if(NOT APOLLO_RUNTIME_NESTED STREQUAL "")
          message(FATAL_ERROR "APOLLO_RUNTIME_DIR has multiple nested sunshine.exe roots")
        endif()
        set(APOLLO_RUNTIME_NESTED "${candidate}")
      endif()
    endforeach()
    if(APOLLO_RUNTIME_NESTED STREQUAL "")
      message(FATAL_ERROR "APOLLO_RUNTIME_DIR does not contain sunshine.exe")
    endif()
    set(APOLLO_RUNTIME_SOURCE "${APOLLO_RUNTIME_NESTED}")
  endif()
  foreach(required_file "sunshine.exe" "zlib1.dll" "assets/desktop.png")
    if(NOT EXISTS "${APOLLO_RUNTIME_SOURCE}/${required_file}")
      message(FATAL_ERROR "APOLLO_RUNTIME_DIR is missing ${required_file}")
    endif()
  endforeach()
  file(SIZE "${APOLLO_RUNTIME_SOURCE}/sunshine.exe" APOLLO_RUNTIME_EXE_SIZE)
  if(APOLLO_RUNTIME_EXE_SIZE EQUAL 0)
    message(FATAL_ERROR "APOLLO_RUNTIME_DIR sunshine.exe is empty")
  endif()
  file(COPY "${APOLLO_RUNTIME_SOURCE}/" DESTINATION "${APOLLO_STAGED}")
else()
  # Verified Apollo portable runtime from validation run 50305926587.
  set(APOLLO_ARCHIVE "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/apollo/apollo-cursor-runtime-6c7aa3c.zip")
  set(APOLLO_EXPECTED "90b8db0be71c0c637d87bf79d00e677d76d35050516ac83bda63fe9e498fcc4f")
  file(SHA256 "${APOLLO_ARCHIVE}" APOLLO_ACTUAL)
  if(NOT APOLLO_ACTUAL STREQUAL APOLLO_EXPECTED)
    message(FATAL_ERROR "Verified Apollo runtime checksum mismatch")
  endif()
  execute_process(COMMAND "${CMAKE_COMMAND}" -E tar xf "${APOLLO_ARCHIVE}"
    WORKING_DIRECTORY "${APOLLO_STAGED}" RESULT_VARIABLE APOLLO_EXTRACT_RESULT)
  if(NOT APOLLO_EXTRACT_RESULT STREQUAL "0")
    message(FATAL_ERROR "Could not extract verified Apollo runtime")
  endif()
endif()

# Wipe the previous remote/ install tree so an old sunshine.exe never lingers.
install(CODE "
  file(REMOVE_RECURSE \"${CMAKE_INSTALL_PREFIX}/remote\")
  " COMPONENT Runtime)
install(DIRECTORY "${APOLLO_STAGED}/"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/remote"
  COMPONENT Runtime)

# 托盘图标随程序一起放到 exe 同目录。
install(FILES
  "${CMAKE_CURRENT_SOURCE_DIR}/../assets/tray_icon.ico"
  "${CMAKE_CURRENT_SOURCE_DIR}/../assets/tray_icon_dark.ico"
  "${CMAKE_CURRENT_SOURCE_DIR}/../assets/tray_icon_light.ico"
  "${CMAKE_CURRENT_SOURCE_DIR}/../assets/tray_icon_unread.ico"
  "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/libsodium/windows/x64/libsodium.dll"
  DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

# 轻柔提示音随程序放到 exe 同目录 sounds/。
install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/../assets/sounds"
  DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

# Goose ACP v1.64.0, from aaif-goose/goose. Pin the upstream release digest.
set(GOOSE_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/goose")
set(GOOSE_ZIP "${GOOSE_ROOT}/goose-acp-x86_64-pc-windows-msvc.zip")
file(SHA256 "${GOOSE_ZIP}" GOOSE_SHA)
if(NOT GOOSE_SHA STREQUAL "733fa0d409c484d3cf74f16f2a565a93076a586e54587310b98396650f4488d1")
  message(FATAL_ERROR "Goose ACP checksum mismatch")
endif()
set(GOOSE_STAGE "${CMAKE_CURRENT_BINARY_DIR}/goose-${GOOSE_SHA}")
file(MAKE_DIRECTORY "${GOOSE_STAGE}")
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar xf "${GOOSE_ZIP}"
  WORKING_DIRECTORY "${GOOSE_STAGE}" RESULT_VARIABLE GOOSE_RESULT)
if(NOT GOOSE_RESULT STREQUAL "0")
  message(FATAL_ERROR "Goose ACP extraction failed")
endif()
install(FILES "${GOOSE_STAGE}/goose-acp.exe" "${GOOSE_ROOT}/LICENSE"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/goose" COMPONENT Runtime)
