# Writes what the desktop app encrypts, then has the web app's code open it.
execute_process(COMMAND "${WRITER}" --write-interop "${OUT}" RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "e2ee_tests --write-interop failed (${rc})")
endif()
execute_process(COMMAND "${NODE}" "${SCRIPT}" check "${OUT}" RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "the web app could not open what the desktop app wrote (${rc})")
endif()
