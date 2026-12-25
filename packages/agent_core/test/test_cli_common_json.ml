open Agent_core_test_deps
open Llm_provider
open Cli_common_json

let rules =
  [ holds "member_str missing key" (fun () ->
      member_str "nope" (`Assoc []) = "")
  ; holds "member_str present" (fun () ->
      member_str "k" (`Assoc [ "k", `String "v" ]) = "v")
  ; holds "member_str null returns default" (fun () ->
      member_str "k" (`Assoc [ "k", `Null ]) = "")
  ; holds "member_int missing key" (fun () ->
      member_int "nope" (`Assoc []) = 0)
  ; holds "member_int present" (fun () ->
      member_int "n" (`Assoc [ "n", `Int 42 ]) = 42)
  ; holds "member_bool missing key" (fun () ->
      member_bool "nope" (`Assoc []) = false)
  ; holds "member_bool present" (fun () ->
      member_bool "b" (`Assoc [ "b", `Bool true ]) = true)
  ]
;;

let suites = [ "cli_common_json", rules ]
