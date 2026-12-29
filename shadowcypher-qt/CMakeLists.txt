cmake_minimum_required(VERSION 3.16)
project(ShadowCypher VERSION 1.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTORCC ON)
set(CMAKE_AUTOUIC ON)

# The desktop app needs Widgets, WebSockets and OpenSSL. The network box
# (ShadowCypher Guard, for a Raspberry Pi) needs only Qt Core and Network:
# build it alone with -DSHADOWCYPHER_DESKTOP=OFF.
option(SHADOWCYPHER_DESKTOP "Build the desktop app and its daemon" ON)
option(SHADOWCYPHER_GUARD "Build shadowcypher-guard, the network box service" ${UNIX})

include(CTest)
include(GNUInstallDirs)
add_subdirectory(core)
if(SHADOWCYPHER_GUARD AND NOT APPLE)
    add_subdirectory(guard)
endif()
if(NOT SHADOWCYPHER_DESKTOP)
    return()
endif()

find_package(Qt6 REQUIRED COMPONENTS Core Widgets Network Concurrent WebSockets)
find_package(OpenSSL REQUIRED)

# End-to-end encryption (the same as the web app's): RNP for OpenPGP, the
# library Thunderbird uses, and libargon2 for the split password. Linux
# distributions ship pkg-config files; elsewhere (vcpkg on Windows) CMake configs.
find_package(PkgConfig QUIET)
if(PkgConfig_FOUND)
    pkg_check_modules(RNP IMPORTED_TARGET librnp>=0.17)
    pkg_check_modules(ARGON2 IMPORTED_TARGET libargon2)
endif()
if(TARGET PkgConfig::RNP)
    set(SC_RNP_TARGET PkgConfig::RNP)
else()
    # rnp-config.cmake (Windows/vcpkg builds) links to the targets RNP's own
    # find modules make; vcpkg's json-c is named json-c::json-c instead.
    find_package(json-c CONFIG REQUIRED)
    find_package(BZip2 REQUIRED)
    find_package(ZLIB REQUIRED)
    if(NOT TARGET JSON-C::JSON-C)
        add_library(JSON-C::JSON-C INTERFACE IMPORTED)
        set_target_properties(JSON-C::JSON-C PROPERTIES INTERFACE_LINK_LIBRARIES json-c::json-c)
    endif()
    find_package(rnp CONFIG REQUIRED)
    set(SC_RNP_TARGET rnp::librnp)
endif()
if(TARGET PkgConfig::ARGON2)
    set(SC_ARGON2_TARGET PkgConfig::ARGON2)
else()
    find_package(unofficial-argon2 CONFIG REQUIRED)
    set(SC_ARGON2_TARGET unofficial::argon2::libargon2)
endif()

# Key derivation, OpenPGP and the chat-room key checks, kept free of widgets so
# the interop tests can use them.
add_library(shadow_e2ee STATIC
    src/crypto/IdentityKdf.cpp
    src/crypto/IdentityKdf.h
    src/crypto/Pgp.cpp
    src/crypto/Pgp.h
    src/crypto/ChatE2ee.cpp
    src/crypto/ChatE2ee.h
)
target_link_libraries(shadow_e2ee PUBLIC Qt6::Core OpenSSL::Crypto ${SC_RNP_TARGET} ${SC_ARGON2_TARGET})
add_subdirectory(daemon)

qt_add_executable(shadowcypher
    src/main.cpp
    src/api/ApiClient.cpp
    src/api/ApiClient.h
    src/LoginDialog.cpp
    src/LoginDialog.h
    src/MainWindow.cpp
    src/MainWindow.h
    src/theme.h
    src/ipc/IpcClient.cpp
    src/ipc/IpcClient.h
    src/widgets/ArcGauge.cpp
    src/widgets/ArcGauge.h
    src/widgets/MiniStat.cpp
    src/widgets/MiniStat.h
    src/widgets/TacticalTerminal.cpp
    src/widgets/TacticalTerminal.h
    src/widgets/PasswordCheckPanel.cpp
    src/widgets/PasswordCheckPanel.h
    src/pages/DashboardPage.cpp
    src/pages/DashboardPage.h
    src/pages/GuardianPage.cpp
    src/pages/GuardianPage.h
    src/pages/CounterIntelPage.cpp
    src/pages/CounterIntelPage.h
    src/pages/ArsenalPage.cpp
    src/pages/ArsenalPage.h
    src/pages/AiPage.cpp
    src/pages/AiPage.h
    src/pages/ShadowScriptPage.cpp
    src/pages/ShadowScriptPage.h
    src/chat/ChatCrypto.cpp
    src/chat/ChatCrypto.h
    src/crypto/IdentitySession.cpp
    src/crypto/IdentitySession.h
    src/widgets/UnlockKeyDialog.cpp
    src/widgets/UnlockKeyDialog.h
    src/pages/ChatPage.cpp
    src/pages/ChatPage.h
    src/pages/MailPage.cpp
    src/pages/MailPage.h
    src/pages/DrivePage.cpp
    src/pages/DrivePage.h
    src/pages/CalendarPage.cpp
    src/pages/CalendarPage.h
    src/pages/GhostPage.cpp
    src/pages/GhostPage.h
    src/pages/CveFeedPage.cpp
    src/pages/CveFeedPage.h
    src/pages/OsintPage.cpp
    src/pages/OsintPage.h
    src/pages/SettingsPage.cpp
    src/pages/SettingsPage.h
    src/pages/NetworkPage.cpp
    src/pages/NetworkPage.h
    src/pages/ThreatPage.cpp
    src/pages/ThreatPage.h
    src/pages/VulnPage.cpp
    src/pages/VulnPage.h
    src/privacy/PrivacyHelper.cpp
    src/privacy/PrivacyHelper.h
)

target_link_libraries(shadowcypher PRIVATE
    Qt6::Core
    Qt6::Widgets
    Qt6::Network
    Qt6::Concurrent
    Qt6::WebSockets
    OpenSSL::Crypto
    shadow_runtime
    shadow_e2ee
)
add_dependencies(shadowcypher shadowcypher-daemon)

if(BUILD_TESTING)
    find_package(Qt6 REQUIRED COMPONENTS Test)
    add_executable(chat_crypto_tests tests/ChatCryptoTests.cpp src/chat/ChatCrypto.cpp src/chat/ChatCrypto.h)
    target_link_libraries(chat_crypto_tests PRIVATE Qt6::Core Qt6::Test OpenSSL::Crypto)
    add_test(NAME chat_crypto_tests COMMAND chat_crypto_tests)

    add_executable(e2ee_tests tests/E2eeTests.cpp)
    target_link_libraries(e2ee_tests PRIVATE shadow_e2ee Qt6::Test)
    target_compile_definitions(e2ee_tests PRIVATE SC_FIXTURES_DIR="${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures")
    add_test(NAME e2ee_tests COMMAND e2ee_tests)

    # Desktop → web: the web app's own code (in headless Chromium) must open
    # and verify what the desktop app encrypts. Runs where Node and Playwright are.
    find_program(NODE_EXECUTABLE node)
    if(NODE_EXECUTABLE)
        execute_process(COMMAND ${NODE_EXECUTABLE} -e "require('playwright')"
                        RESULT_VARIABLE SC_PLAYWRIGHT_MISSING OUTPUT_QUIET ERROR_QUIET)
        if(SC_PLAYWRIGHT_MISSING EQUAL 0)
            add_test(NAME web_interop
                COMMAND ${CMAKE_COMMAND}
                    -DWRITER=$<TARGET_FILE:e2ee_tests>
                    -DNODE=${NODE_EXECUTABLE}
                    -DSCRIPT=${CMAKE_CURRENT_SOURCE_DIR}/tests/interop/web-interop.mjs
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/desktop-e2ee.json
                    -P ${CMAKE_CURRENT_SOURCE_DIR}/tests/interop/run-web-interop.cmake)
        else()
            message(STATUS "Playwright not found: skipping the web_interop test")
        endif()
    endif()
endif()

if(NOT MSVC)
    target_compile_options(shadowcypher PRIVATE -Wall -Wextra -O2)
else()
    target_compile_options(shadowcypher PRIVATE /W3 /O2)
endif()

if(UNIX AND NOT APPLE)
    # Ghost mode's kill-switch: the only code that runs as root. Launched through
    # pkexec with a single fixed verb, and kept free of Qt so it stays small.
    add_executable(shadowcypher-privacy-helper privacy-helper/main.cpp)
    target_compile_options(shadowcypher-privacy-helper PRIVATE -Wall -Wextra)
    # Runs as root: no $ORIGIN-relative library search path.
    set_target_properties(shadowcypher-privacy-helper PROPERTIES INSTALL_RPATH "")
    add_dependencies(shadowcypher shadowcypher-privacy-helper)

    set(SC_PRIVACY_HELPER_PATH
        "${CMAKE_INSTALL_FULL_LIBEXECDIR}/shadowcypher/shadowcypher-privacy-helper")
    target_compile_definitions(shadowcypher PRIVATE
        SC_PRIVACY_HELPER="${SC_PRIVACY_HELPER_PATH}")

    # polkit only reads actions from /usr/share, whatever the install prefix.
    set(POLKIT_ACTIONS_DIR "/usr/share/polkit-1/actions" CACHE PATH "polkit actions directory")
    configure_file(packaging/linux/site.shadowcypher.privacy.policy.in
                   ${CMAKE_CURRENT_BINARY_DIR}/site.shadowcypher.privacy.policy @ONLY)

    install(TARGETS shadowcypher-privacy-helper
        RUNTIME DESTINATION ${CMAKE_INSTALL_LIBEXECDIR}/shadowcypher)
    install(FILES ${CMAKE_CURRENT_BINARY_DIR}/site.shadowcypher.privacy.policy
        DESTINATION ${POLKIT_ACTIONS_DIR})
endif()

install(TARGETS shadowcypher DESTINATION bin)
# Optional mission scripts for the ShadowScript page (searched at runtime too).
if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/../shadowscript/missions")
    install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/../shadowscript/missions"
        DESTINATION share/shadowcypher)
endif()
install(FILES assets/shadowcypher.desktop DESTINATION share/applications)
install(FILES assets/icon-512.png
    DESTINATION share/icons/hicolor/512x512/apps
    RENAME shadowcypher.png)

# Debian/Ubuntu package: cpack -G DEB in a build configured with
# -DCMAKE_INSTALL_PREFIX=/usr. It depends on the distribution's own Qt and
# OpenSSL (found by dpkg-shlibdeps), so it suits releases that ship Qt 6.4 or
# later: Debian 12, Ubuntu 24.04 and newer. Other systems use the AppImage.
set(CPACK_PACKAGE_NAME "shadowcypher")
set(CPACK_PACKAGE_VENDOR "ShadowCypher")
set(CPACK_PACKAGE_CONTACT "ShadowCypher <admin@shadowcypher.site>")
set(CPACK_PACKAGE_HOMEPAGE_URL "https://shadowcypher.site")
set(CPACK_PACKAGE_DESCRIPTION_SUMMARY
    "Personal security platform: network guardian, CVE feed, encrypted mail, Ghost mode")
set(CPACK_RESOURCE_FILE_LICENSE "${CMAKE_CURRENT_SOURCE_DIR}/../LICENSE")
set(CPACK_DEBIAN_FILE_NAME DEB-DEFAULT)
set(CPACK_DEBIAN_PACKAGE_SECTION "net")
set(CPACK_DEBIAN_PACKAGE_SHLIBDEPS ON)
set(CPACK_DEBIAN_PACKAGE_DEPENDS "qt6-wayland, policykit-1 | polkitd")
set(CPACK_DEBIAN_PACKAGE_RECOMMENDS "nmap, tor, iptables")
set(CPACK_DEBIAN_PACKAGE_SUGGESTS
    "whois, dnsutils, iw, net-tools, lynis, rkhunter, libimage-exiftool-perl, binwalk")
include(CPack)
