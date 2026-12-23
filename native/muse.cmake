# Only the Anees app's private build marks Muse's vocabulary and output weights
# as eligible for llama.cpp's lazy file mapping. The app enables it for Core.
if(NOT PROJECT_NAME STREQUAL "llama.cpp")
    return()
endif()

function(anees_muse_weights)
    set(source "${CMAKE_SOURCE_DIR}/src/models/muse-glimmer.cpp")
    set(patch "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/muse.patch")
    set(copy "${CMAKE_BINARY_DIR}/anees-muse-glimmer.cpp")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${source}" "${patch}")
    execute_process(COMMAND /usr/bin/patch -s -f -F 0 -o - -r /dev/null "${source}" -i "${patch}"
                    OUTPUT_VARIABLE contents COMMAND_ERROR_IS_FATAL ANY)
    file(CONFIGURE OUTPUT "${copy}" CONTENT "@contents@" @ONLY)
    get_target_property(sources llama SOURCES)
    if(NOT source IN_LIST sources)
        message(FATAL_ERROR "Missing Muse Glimmer source in llama.cpp")
    endif()
    list(REMOVE_ITEM sources "${source}")
    set_property(TARGET llama PROPERTY SOURCES "${sources};${copy}")
    set_source_files_properties("${copy}" TARGET_DIRECTORY llama PROPERTIES
        SKIP_UNITY_BUILD_INCLUSION ON INCLUDE_DIRECTORIES "${CMAKE_SOURCE_DIR}/src/models")
endfunction()

cmake_language(DEFER CALL anees_muse_weights)
