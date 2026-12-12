# Shared folders

An operator can inspect a file or copy it to a new name using a Lane action.
The example works on files at the root of a registered folder. It runs on
demand and has no host folder mounts. It does not watch for changes or sign in
to a cloud account. A local sync client handles any network transfer.

## Set up

1. From the repository root build the worker in the Docker engine MASC uses.

   ```sh
   docker build -f addons/shared-folders/Dockerfile -t masc-lane-shared-folders:0.1.0 addons
   ```

2. Copy the [declaration](../../docs/examples/lane-addons/shared-folders.toml)
   to your configuration directory under `lane-addons/`. Point `manifest_path`
   at the reviewed `addons/shared-folders/lane.toml` on the server. This
   package requires an operator declaration. Its observations are private.
3. Register the local folders with new names on the host. Running `storage set`
   on an existing name replaces all its Keeper and Lane grants.

   ```sh
   masc storage set studio "/path/to/Studio" --unassigned
   masc storage set review "/path/to/Review" --unassigned
   ```

4. Give the running `shared-folders` installation read access to `studio`
   and read and add access to `review` in the Dashboard. The worker cannot
   use an existing Keeper's grant. A new worker configuration requires
   a fresh grant. See the [host request contract](../../docs/guides/lane-addon-toml.md#공유-폴더).

## Use

From the installation's Actions view choose **Read a file and show its digest**.
The action body for a file named `take.wav` is

```json
{"kind":"inspect","source":"studio","name":"take.wav"}
```

For **Copy a file to a new name** use

```json
{"kind":"copy","source":"studio","name":"take.wav","destination":"review","new_name":"take-01.wav"}
```

Check that the action receipt reports `queued: true`. In `storage/transfers`,
match the action request ID to the receipt before reading the result. The
previous result may remain visible until the next observation. A successful copy
ends with `storage_add · ok`, the byte count and SHA-256. A successful
inspection ends with `storage_read · ok`. A different file under the same
name gives `different_file`. Identical bytes can be submitted again. The
worker never overwrites or removes an existing file.

A copy needs one read followed by one separately authorized addition. Each
request must fit the worker frame including base64 and JSON. Check the
destination if the worker stops, the receipt is missing, or the host reports
`publication_incomplete` or `publication_uncertain`. This example holds one
pending transfer in memory and does not resume it after restart. MASC records
the action arguments (including file names), status and receipt. The worker
keeps file bytes out of its observations. If another action arrives before
the previous result is observed, it receives `failed_before_effect`.
Wait for the final observation and submit the new action with a fresh ID.
