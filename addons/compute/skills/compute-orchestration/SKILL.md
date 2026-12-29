---
name: compute-orchestration
description: Run independent offline calculations, checks or experiments for the current task on one or more temporary Linux VMs. Collect evidence and release the machines automatically.
---

Use this when separate machines or parallel work will help an assigned task.
Keep the plan, credentials and decisions in the Keeper. Each VM has a fresh
working directory, the selected image's tools and the input artifacts you
explicitly pass. It has no network or shared project checkout.

1. Find the installed Compute tools with `keeper_tool_search`. Call
   `compute_profiles` to check your own access. If `access` is `not_granted`,
   no job was submitted. Continue without Compute and report the constraint
   if the task needs it. Do not retry or submit under another identity.
   An authorized read returns the images, CPU and memory available, free queue
   slots and `wake_on_finish`. These numbers are a snapshot. Use the smallest
   suitable profile for each independent job. Use programs present in the
   selected image. A shell job can check for an optional program with
   `command -v` before using it.
2. For one job use `compute_submit`. For several, call `compute_group_submit`
   once with a stable `request_id` and a `jobs` list. Each member needs a
   distinct `name`, a `profile` and an `argv`. For example, two independent
   checks of a saved artifact on a worker offering an `arm64` profile could use
   the following arguments. Replace the artifact handle with an accessible one.

   ```json
   {
     "request_id": "sample-checks-1",
     "jobs": [
       {"name": "digest", "profile": "arm64", "argv": ["sha256sum", "sample"],
        "inputs": [{"path": "sample", "artifact": "<artifact>"}]},
       {"name": "bytes", "profile": "arm64", "argv": ["stat", "-c", "%s", "sample"],
        "inputs": [{"path": "sample", "artifact": "<artifact>"}]}
     ]
   }
   ```

3. The worker accepts the whole group together. Split the work into smaller
   groups if it exceeds the free queue slots or 2 MiB of distinct input
   artifacts per group. Repeated inputs take space for every copy in the
   4 MiB encoded request. If the reply was lost,
   repeat the exact request with the same ID. Record the returned `group_id`
   and job IDs. Continue other work while the worker starts machines within
   its limits and reclaims each as it finishes.
4. With `wake_on_finish`, resume on `compute_group_finished` or
   `compute_finished`. Otherwise check status on your next turn. Use
   `compute_group_status` for the group and `compute_status` for individual
   receipts. Cancel unnecessary work with `compute_group_cancel` or
   `compute_cancel`. Check that release has finished.
5. Review each outcome. Fetch `stdout`, `stderr` or a declared output using
   `compute_result_file` with its job ID. A later stage can take a saved
   result as an input artifact. Inspect uncertain outcomes before attempting
   a replacement. Base your answer on the results you actually obtained.
