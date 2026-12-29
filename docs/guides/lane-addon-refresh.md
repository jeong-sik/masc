# When Lane Add-ons observe sources

Installing an Add-on performs an initial observation. An explicit `observe`
request always invokes its worker, including when source bytes are unchanged.
This preserves workers that intentionally take another sample or update their
own state. Completing an Add-on action also retains the existing follow-up
observation.

Automatic activity follows the sources in the binding:

| Bound source | Automatic activity |
|---|---|
| `snapshot_file` | A completed Keeper tool is a hint to capture the explicitly bound file again. |
| `msx_capture` | A completed MSX load, eject, restore, disk change, press, step or step-until-change operation. |
| `browser_document` | A completed Browser session, navigation, action or interaction operation, and each new observation, failure or detach of the browser Add-on installation its `installation_id` names. |
| `lane_output` | Existing notifications from the declared producer in the same run. Unrelated Keeper tools do not wake the consumer. |
| No external sources | Initial/explicit observation and the Add-on's own action lifecycle. Unrelated Keeper tools do not sample an owned environment. |

Packages default to `every_hint`: source interest filtering still applies, but
every matching hint invokes the worker even for equal captures. A package whose
automatic observation depends only on changed captured input can opt in:

```toml
[interface]
refresh_policy = "source_changes"
```

With this policy the host compares automatic captures when the binding has
at least one source and every source is a `snapshot_file` or a `lane_output`.
The two kinds can be combined. File envelopes include hashes of the original
bytes. For a Lane output the host omits only `observed_at` from each observation
before comparing the captured envelopes. Capturing the same completed generation
twice can skip a call. A new generation can change the envelope even when the
displayed value stays the same.

If the capture matches the last successful commit, the host skips the worker
call, leaves the observation sequence unchanged and sends no downstream wake.
`unchanged_source_refreshes` in instance inspection counts these skips.

A changed capture, unavailable source, or recovery produces a new observation.
A failed worker/commit is retried on the next relevant activity even if source
bytes match an earlier success. Explicit observations take precedence when they
coalesce with automatic refresh hints.

Bindings with a native browser, MSX or DOS capture always sample the worker
on a matching hint, even when the other sources are files or Lane outputs.

This is not a file watcher. An export written outside Keeper activity needs an
explicit observation or a later activity hint. Browser/MSX changes outside the
relayed tool lifecycle likewise need an explicit capture. Bindings currently
have no Keeper-source ownership field, so this policy does not guess which
Keeper owns a file from its name, path, or tool arguments.
