cmake_minimum_required(VERSION 3.16)
project(shadowos-guide VERSION 1.0.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)

find_package(Qt6 REQUIRED COMPONENTS Core Gui Widgets)

# The window without main(), so that the tests can open it too. The colours are
# the installer's: the two are seen on the same day.
add_library(guide STATIC
    src/Guide.cpp src/Guide.h
    src/Keys.cpp src/Keys.h
    src/Machine.cpp src/Machine.h
)
target_include_directories(guide PUBLIC src ../installer/src)
target_link_libraries(guide PUBLIC Qt6::Core Qt6::Gui Qt6::Widgets)
target_compile_options(guide PRIVATE -Wall -Wextra -O2)

add_executable(shadowos-guide src/main.cpp)
target_link_libraries(shadowos-guide PRIVATE guide)
target_compile_options(shadowos-guide PRIVATE -Wall -Wextra -O2)

install(TARGETS shadowos-guide RUNTIME DESTINATION bin)

include(CTest)
if(BUILD_TESTING)
    find_package(Qt6 REQUIRED COMPONENTS Test)
    add_executable(guide-tests tests/tests.cpp)
    target_link_libraries(guide-tests PRIVATE guide Qt6::Test)
    target_compile_definitions(guide-tests PRIVATE
        DESKTOP_CONFIG="${CMAKE_CURRENT_SOURCE_DIR}/../profile/airootfs/etc/shadowos/desktop/hyprland.lua")
    add_test(NAME guide COMMAND guide-tests)
    set_tests_properties(guide PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
endif()
