### Exempt

- Test only: a fixture's sandbox teardown tries a failed removal of its keeper's persistent containers three times, each under the budget production reads, so a full run's loaded Docker daemon no longer fails cases whose own assertions passed; `test_keeper_tool_dispatch_runtime` asserts the repeat and its last-failure rule; no product behavior change (#PRNUM).
