# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(gitapps LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "gitapps")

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
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd4100)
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

# Zero-dependency startup on clean Windows: ship the MSVC runtime
# app-local next to the exe (Microsoft-supported deployment), so
# machines without VC++ Redistributable do not fail with
# "MSVCP140.dll was not found". Fail the install step loudly if
# the runtime libraries cannot be located on the build machine.
# Do NOT use InstallRequiredSystemLibraries: on the CI image it
# produced a self-referential install rule for msvcp140.dll (source
# resolved to runner/Release/msvcp140.dll, which does not exist yet)
# and omitted msvcp140 from the bundle. The exe's import table needs
# exactly the three DLLs below; locate them explicitly in the MSVC
# redist directory and copy them with install(CODE) using absolute
# source paths, avoiding DESTINATION duplicate-rule path resolution.
# install(CODE) does NOT expand generator expressions: the default
# CMAKE_INSTALL_PREFIX here is literally "$<TARGET_FILE_DIR:gitapps>"
# (see BUILD_BUNDLE_DIR above), so copying to
# "${CMAKE_INSTALL_PREFIX}" fails with Invalid argument (CI #10).
# The CODE blocks below therefore compute the real destination at
# install time: use CMAKE_INSTALL_PREFIX as-is when it is a real
# path (e.g. flutter's --prefix .../runner/Release), and when it
# still contains a generator expression fall back to the bundle dir
# it denotes, "<binary dir>/runner/<config>", baked in at configure
# time plus CMAKE_INSTALL_CONFIG_NAME at install time. $ENV{DESTDIR}
# is prepended like regular install rules do. The workflow stage
# step copies them again as a second line of defense.
set(_gitapps_dest_code "
  set(_gitapps_dest \"\${CMAKE_INSTALL_PREFIX}\")
  string(FIND \"\${_gitapps_dest}\" \"\$<\" _gitapps_genex_pos)
  if(NOT _gitapps_genex_pos EQUAL -1)
    set(_gitapps_dest \"${CMAKE_BINARY_DIR}/runner\")
    if(CMAKE_INSTALL_CONFIG_NAME)
      string(APPEND _gitapps_dest \"/\${CMAKE_INSTALL_CONFIG_NAME}\")
    endif()
  endif()
  if(DEFINED ENV{DESTDIR} AND NOT \"\$ENV{DESTDIR}\" STREQUAL \"\")
    set(_gitapps_dest \"\$ENV{DESTDIR}\${_gitapps_dest}\")
  endif()
  ")
set(_crt_dirs "")
if(DEFINED ENV{VCToolsRedistDir})
  file(GLOB _glob "$ENV{VCToolsRedistDir}/x64/Microsoft.VC*.CRT")
  list(APPEND _crt_dirs ${_glob})
endif()
# Compiler lives in VC/Tools/MSVC/<ver>/bin/Hostx64/x64; the redist
# tree is VC/Redist/MSVC/<ver>/x64/Microsoft.VC*.CRT.
get_filename_component(_compiler_dir "${CMAKE_CXX_COMPILER}" DIRECTORY)
file(GLOB _glob
  "${_compiler_dir}/../../../../../../Redist/MSVC/*/x64/Microsoft.VC*.CRT")
list(APPEND _crt_dirs ${_glob})
foreach(_pf "$ENV{ProgramFiles}" "$ENV{ProgramFiles\(x86\)}")
  if(_pf)
    file(GLOB _glob
      "${_pf}/Microsoft Visual Studio/*/*/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT")
    list(APPEND _crt_dirs ${_glob})
  endif()
endforeach()
if(_crt_dirs)
  list(REMOVE_DUPLICATES _crt_dirs)
  list(SORT _crt_dirs COMPARE NATURAL ORDER DESCENDING)
endif()
message(STATUS "MSVC redist CRT dirs searched: ${_crt_dirs}")
foreach(_dll msvcp140.dll vcruntime140.dll vcruntime140_1.dll)
  set(_found "")
  foreach(_dir ${_crt_dirs})
    if(EXISTS "${_dir}/${_dll}")
      set(_found "${_dir}/${_dll}")
      break()
    endif()
  endforeach()
  if(_found)
    get_filename_component(_found "${_found}" REALPATH)
    message(STATUS "App-local runtime ${_dll} <- ${_found}")
    install(CODE "${_gitapps_dest_code}
      file(COPY \"${_found}\" DESTINATION \"\${_gitapps_dest}\")
      message(STATUS \"Installing: \${_gitapps_dest}/${_dll}\")
      " COMPONENT Runtime)
  else()
    message(WARNING
      "MSVC runtime ${_dll} not found in redist dirs; "
      "install step will fail for non-Debug configurations")
  endif()
endforeach()
install(CODE "${_gitapps_dest_code}
  if(NOT \"\${CMAKE_INSTALL_CONFIG_NAME}\" STREQUAL \"Debug\")
    foreach(_dll msvcp140.dll vcruntime140.dll vcruntime140_1.dll)
      if(NOT EXISTS \"\${_gitapps_dest}/\${_dll}\")
        message(FATAL_ERROR \"Missing app-local runtime DLL: \${_dll} (clean-system startup would fail)\")
      endif()
    endforeach()
    message(STATUS \"App-local MSVC runtime DLLs verified\")
  endif()
  " COMPONENT Runtime)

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
