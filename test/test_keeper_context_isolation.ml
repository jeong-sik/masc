(** Integration tests: multi-keeper context isolation.

    Verifies that when multiple keepers run concurrently (simulated),
    each keeper's AGENT_CORE Context.t remains independent.

    Covers:
    - Two keepers with separate contexts never cross-contaminate
    - Checkpoint save/load preserves context identity *)

open Alcotest

module Ctx = Agent_core.Context

(* ── Helpers ─────────────────────────────────────── *)

let create_ctx () = Ctx.create_sync ()

let ctx_has_key ctx k =
  match Ctx.get ctx k with Some _ -> true | None -> false

let ctx_get_string ctx k =
  match Ctx.get ctx k with
  | Some (`String s) -> s
  | _ -> failwith ("expected string for key: " ^ k)

let decode_ctx json =
  match Ctx.of_json json with
  | Ok ctx -> ctx
  | Error error -> failf "context roundtrip decode failed: %s" (Ctx.decode_error_to_string error)

(* ── Test: Basic Isolation ───────────────────────── *)

let test_basic_isolation () =
  (* Two keepers, each with their own context *)
  let ctx_alice = create_ctx () in
  let ctx_bob = create_ctx () in
  (* Each writes keeper-specific state *)
  Ctx.set ctx_alice "keeper" (`String "alice");
  Ctx.set ctx_alice "turn" (`Int 1);
  Ctx.set ctx_alice "secret" (`String "alice_only");
  Ctx.set ctx_bob "keeper" (`String "bob");
  Ctx.set ctx_bob "turn" (`Int 5);
  Ctx.set ctx_bob "work_item" (`String "PR-5677");
  (* Verify no cross-contamination *)
  check string "alice keeper" "alice" (ctx_get_string ctx_alice "keeper");
  check string "coder keeper" "bob" (ctx_get_string ctx_bob "keeper");
  check bool "alice has no work_item" false (ctx_has_key ctx_alice "work_item");
  check bool "coder has no secret" false (ctx_has_key ctx_bob "secret")

(* ── Test: Checkpoint Roundtrip Isolation ─────────── *)

let test_checkpoint_roundtrip_isolation () =
  let ctx_a = create_ctx () in
  let ctx_b = create_ctx () in
  Ctx.set ctx_a "state" (`String "working");
  Ctx.set ctx_b "state" (`String "idle");
  (* Simulate checkpoint: serialize both *)
  let json_a = Ctx.to_json ctx_a in
  let json_b = Ctx.to_json ctx_b in
  (* Simulate resume: deserialize *)
  let restored_a = decode_ctx json_a in
  let restored_b = decode_ctx json_b in
  (* Mutate restored_a — should not affect restored_b *)
  Ctx.set restored_a "state" (`String "working");
  Ctx.set restored_a "new_key" (`String "from_a");
  check string "restored_b unchanged" "idle" (ctx_get_string restored_b "state");
  check bool "restored_b no new_key" false (ctx_has_key restored_b "new_key");
  (* Original contexts also unaffected *)
  check string "original_a unchanged" "working" (ctx_get_string ctx_a "state")

(* ── Test: Copy-Based Resume Isolation ───────────── *)

let test_copy_resume_isolation () =
  (* Simulates Agent.resume path: Context.copy checkpoint.context *)
  let checkpoint_ctx = create_ctx () in
  Ctx.set checkpoint_ctx "trace_id" (`String "abc-123");
  Ctx.set checkpoint_ctx "turn_count" (`Int 3);
  (* Two keepers resume from the same checkpoint *)
  let ctx_k1 = Ctx.copy checkpoint_ctx in
  let ctx_k2 = Ctx.copy checkpoint_ctx in
  (* Each modifies its own copy *)
  Ctx.set ctx_k1 "turn_count" (`Int 4);
  Ctx.set ctx_k1 "k1_only" (`String "data");
  Ctx.set ctx_k2 "turn_count" (`Int 10);
  Ctx.set ctx_k2 "k2_only" (`String "other");
  (* Verify independence *)
  check bool "k1 turn = 4" true (Ctx.get ctx_k1 "turn_count" = Some (`Int 4));
  check bool "k2 turn = 10" true (Ctx.get ctx_k2 "turn_count" = Some (`Int 10));
  check bool "checkpoint unchanged" true
    (Ctx.get checkpoint_ctx "turn_count" = Some (`Int 3));
  check bool "k1 no k2_only" false (ctx_has_key ctx_k1 "k2_only");
  check bool "k2 no k1_only" false (ctx_has_key ctx_k2 "k1_only")

(* ── Test: Scoped Key Collision ──────────────────── *)

let test_scoped_key_collision () =
  (* Both keepers use the same key name but in different contexts *)
  let ctx_a = create_ctx () in
  let ctx_b = create_ctx () in
  Ctx.set_scoped ctx_a Ctx.Session "trace_id" (`String "trace-AAA");
  Ctx.set_scoped ctx_b Ctx.Session "trace_id" (`String "trace-BBB");
  Ctx.set_scoped ctx_a Ctx.User "name" (`String "Alice");
  Ctx.set_scoped ctx_b Ctx.User "name" (`String "Bob");
  (* Same key name, different contexts *)
  check bool "a session" true
    (Ctx.get_scoped ctx_a Ctx.Session "trace_id" = Some (`String "trace-AAA"));
  check bool "b session" true
    (Ctx.get_scoped ctx_b Ctx.Session "trace_id" = Some (`String "trace-BBB"));
  check bool "a user" true
    (Ctx.get_scoped ctx_a Ctx.User "name" = Some (`String "Alice"));
  check bool "b user" true
    (Ctx.get_scoped ctx_b Ctx.User "name" = Some (`String "Bob"))

(* ── Runner ──────────────────────────────────────── *)

let () =
  run "Keeper Context Isolation" [
    "basic", [
      test_case "separate contexts" `Quick test_basic_isolation;
      test_case "scoped key collision" `Quick test_scoped_key_collision;
    ];
    "checkpoint", [
      test_case "roundtrip isolation" `Quick test_checkpoint_roundtrip_isolation;
      test_case "copy-based resume" `Quick test_copy_resume_isolation;
    ];
  ]
