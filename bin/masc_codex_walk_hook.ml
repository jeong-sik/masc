(* The pre-tool hook MASC gives a Codex client that carries a walk
   (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.3):

     masc-codex-walk-hook <the desk's socket>

   Codex starts it before every tool call and reads its exit status. It is a
   program of its own because the server's executable is too heavy to start
   that often (RFC §3.9). *)
let () =
  match Sys.argv with
  | [| _; socket |] -> exit (Codex_walk_hook.run ~socket)
  | _ ->
    prerr_endline "usage: masc-codex-walk-hook <socket>";
    exit Codex_walk_hook.refused_status
;;
