cmake_minimum_required(VERSION 3.16)

find_package(Qt6 6.4 REQUIRED COMPONENTS Core Network)
find_package(OpenSSL 3 REQUIRED)

add_library(guard_lib STATIC
    Auth.cpp Auth.h
    Guard.cpp Guard.h
    Http.cpp Http.h
    NetWatch.cpp NetWatch.h
    Tls.cpp Tls.h
    WebServer.cpp WebServer.h
)
target_include_directories(guard_lib PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(guard_lib PUBLIC shadow_runtime Qt6::Core Qt6::Network OpenSSL::Crypto)
target_compile_options(guard_lib PRIVATE -Wall -Wextra -O2)

add_executable(shadowcypher-guard main.cpp)
target_link_libraries(shadowcypher-guard PRIVATE guard_lib)
target_compile_options(shadowcypher-guard PRIVATE -Wall -Wextra -O2)
# The dashboard's page, built into the program so the box needs no web files.
qt_add_resources(shadowcypher-guard "dashboard"
    PREFIX "/web"
    BASE web
    FILES web/index.html web/app.js web/style.css web/icon.svg)

install(TARGETS shadowcypher-guard RUNTIME DESTINATION bin)

if(BUILD_TESTING)
    find_package(Qt6 REQUIRED COMPONENTS Test)
    add_executable(guard_tests tests/GuardTests.cpp)
    target_link_libraries(guard_tests PRIVATE guard_lib Qt6::Test)
    qt_add_resources(guard_tests "dashboard_test"
        PREFIX "/web"
        BASE web
        FILES web/index.html web/app.js web/style.css web/icon.svg)
    add_test(NAME guard_tests COMMAND guard_tests)
endif()
