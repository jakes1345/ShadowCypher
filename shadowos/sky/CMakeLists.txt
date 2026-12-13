cmake_minimum_required(VERSION 3.16)
project(shadowos-sky VERSION 1.0.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

find_package(Qt6 REQUIRED COMPONENTS Core Gui)
find_package(PkgConfig REQUIRED)
pkg_check_modules(WAYLAND REQUIRED IMPORTED_TARGET wayland-client)
pkg_get_variable(WAYLAND_PROTOCOLS wayland-protocols pkgdatadir)
pkg_get_variable(WAYLAND_SCANNER wayland-scanner wayland_scanner)
if(NOT WAYLAND_PROTOCOLS OR NOT WAYLAND_SCANNER)
    message(FATAL_ERROR "wayland-protocols and wayland-scanner are needed: pacman -S wayland wayland-protocols")
endif()

# What reads the connections and draws the picture, apart from the screen it
# is drawn on, so that the tests can use it without one.
add_library(sky STATIC
    src/Sockets.cpp src/Sockets.h
    src/Owners.cpp src/Owners.h
    src/Sky.cpp src/Sky.h
    src/Picture.cpp src/Picture.h
    src/Machine.cpp src/Machine.h
    src/Thrift.h
)
target_include_directories(sky PUBLIC src)
target_link_libraries(sky PUBLIC Qt6::Core Qt6::Gui)
target_compile_options(sky PRIVATE -Wall -Wextra -O2)

# The compositor's side of the conversation, written out by wayland-scanner.
# layer-shell is how a program says "I am the background". Its description is
# kept here because wayland-protocols does not carry it; xdg-shell is only
# there because layer-shell's description refers to it.
set(PROTOCOLS
    "${CMAKE_CURRENT_SOURCE_DIR}/protocol/wlr-layer-shell-unstable-v1.xml"
    "${WAYLAND_PROTOCOLS}/stable/xdg-shell/xdg-shell.xml"
    "${WAYLAND_PROTOCOLS}/stable/viewporter/viewporter.xml"
    "${WAYLAND_PROTOCOLS}/staging/fractional-scale/fractional-scale-v1.xml"
)
set(PROTOCOL_SOURCES)
foreach(xml IN LISTS PROTOCOLS)
    get_filename_component(name "${xml}" NAME_WE)
    add_custom_command(
        OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/${name}-client.h" "${CMAKE_CURRENT_BINARY_DIR}/${name}.c"
        COMMAND "${WAYLAND_SCANNER}" client-header "${xml}" "${CMAKE_CURRENT_BINARY_DIR}/${name}-client.h"
        COMMAND "${WAYLAND_SCANNER}" private-code "${xml}" "${CMAKE_CURRENT_BINARY_DIR}/${name}.c"
        DEPENDS "${xml}"
        VERBATIM)
    list(APPEND PROTOCOL_SOURCES "${CMAKE_CURRENT_BINARY_DIR}/${name}.c" "${CMAKE_CURRENT_BINARY_DIR}/${name}-client.h")
endforeach()

add_executable(shadowos-sky
    src/main.cpp
    src/Screen.cpp src/Screen.h
    ${PROTOCOL_SOURCES}
)
target_include_directories(shadowos-sky PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
target_link_libraries(shadowos-sky PRIVATE sky PkgConfig::WAYLAND)
target_compile_definitions(shadowos-sky PRIVATE SKY_VERSION="${PROJECT_VERSION}")
target_compile_options(shadowos-sky PRIVATE -Wall -Wextra -O2)

install(TARGETS shadowos-sky RUNTIME DESTINATION bin)

include(CTest)
if(BUILD_TESTING)
    find_package(Qt6 REQUIRED COMPONENTS Test)
    add_executable(sky-tests tests/tests.cpp)
    set_target_properties(sky-tests PROPERTIES AUTOMOC ON)
    target_link_libraries(sky-tests PRIVATE sky Qt6::Test)
    add_test(NAME sky COMMAND sky-tests)
    set_tests_properties(sky PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
