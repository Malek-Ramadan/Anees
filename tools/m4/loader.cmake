# Build patched copies under build-m4. Leave the checked-out sources intact.
if(NOT PROJECT_NAME STREQUAL "llama.cpp")
    return()
endif()

function(qwen4_replace_source target source name)
    get_target_property(root ${target} SOURCE_DIR)
    set(original "${root}/${source}")
    set(patch "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/${name}.patch")
    set(output "${CMAKE_BINARY_DIR}/qwen4-${name}.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${original}" "${patch}")
    execute_process(COMMAND /usr/bin/patch -s -o - "${original}" -i "${patch}"
                    OUTPUT_VARIABLE contents COMMAND_ERROR_IS_FATAL ANY)
    file(CONFIGURE OUTPUT "${output}" CONTENT "@contents@" @ONLY)
    get_target_property(sources ${target} SOURCES)
    if(NOT source IN_LIST sources AND NOT original IN_LIST sources)
        message(FATAL_ERROR "Unexpected llama.cpp source list for ${source}")
    endif()
    list(REMOVE_ITEM sources "${source}" "${original}")
    set_property(TARGET ${target} PROPERTY SOURCES "${sources};${output}")
    set_source_files_properties("${output}" TARGET_DIRECTORY ${target} PROPERTIES
        SKIP_UNITY_BUILD_INCLUSION ON INCLUDE_DIRECTORIES "${CMAKE_SOURCE_DIR}/src/models")
endfunction()

cmake_language(DEFER CALL qwen4_replace_source llama llama-model-loader.cpp loader)
cmake_language(DEFER CALL qwen4_replace_source llama models/qwen4exp.cpp graph)
cmake_language(DEFER CALL qwen4_replace_source llama-cli-impl cli-context.cpp cli)
