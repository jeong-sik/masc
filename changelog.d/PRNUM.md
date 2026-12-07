### Fixed

- Test: `test_lane_addon_native_runtime` publishes test operator access at start and `test_mcp_tool_matrix` expects `masc_keeper_down` to be refused in its host-tool case runner, so neither suite fails with "caller is not authorized for this Keeper" since the D7 caller judgment (#57604, #57605) (#PRNUM).
