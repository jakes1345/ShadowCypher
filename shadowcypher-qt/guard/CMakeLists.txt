cmake_minimum_required(VERSION 3.16)

find_package(Qt6 6.4 REQUIRED COMPONENTS Core Network)

add_executable(shadowcypher-guard
    main.cpp
    Guard.cpp
    Guard.h
    NetWatch.cpp
    NetWatch.h
)
target_include_directories(shadowcypher-guard PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(shadowcypher-guard PRIVATE shadow_runtime Qt6::Core Qt6::Network)
target_compile_options(shadowcypher-guard PRIVATE -Wall -Wextra -O2)

install(TARGETS shadowcypher-guard RUNTIME DESTINATION bin)
