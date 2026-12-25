type t =
  | Identity_overrides
  | Groups
  | Runtime
  | Prompt_overrides
  | Skills
  | Keepers
  | Patches
  | Lane_addons
  | Candle_policy
  | Repositories
  | Presets
  | Approval_modes
  | Lane_subscriptions
  | Channel_bindings
  | Schedules

(* The match is total, so a new constructor does not compile until it has a
   place in the write order. The test suite checks [all] against it. *)
let position = function
  | Identity_overrides -> 0
  | Groups -> 1
  | Runtime -> 2
  | Prompt_overrides -> 3
  | Skills -> 4
  | Keepers -> 5
  | Patches -> 6
  | Lane_addons -> 7
  | Candle_policy -> 8
  | Repositories -> 9
  | Presets -> 10
  | Approval_modes -> 11
  | Lane_subscriptions -> 12
  | Channel_bindings -> 13
  | Schedules -> 14

let all =
  [ Identity_overrides
  ; Groups
  ; Runtime
  ; Prompt_overrides
  ; Skills
  ; Keepers
  ; Patches
  ; Lane_addons
  ; Candle_policy
  ; Repositories
  ; Presets
  ; Approval_modes
  ; Lane_subscriptions
  ; Channel_bindings
  ; Schedules
  ]

let to_string = function
  | Identity_overrides -> "identity_overrides"
  | Groups -> "groups"
  | Runtime -> "runtime"
  | Prompt_overrides -> "prompt_overrides"
  | Skills -> "skills"
  | Keepers -> "keepers"
  | Patches -> "patches"
  | Lane_addons -> "lane_addons"
  | Candle_policy -> "candle_policy"
  | Repositories -> "repositories"
  | Presets -> "presets"
  | Approval_modes -> "approval_modes"
  | Lane_subscriptions -> "lane_subscriptions"
  | Channel_bindings -> "channel_bindings"
  | Schedules -> "schedules"

let of_string text = List.find_opt (fun item -> String.equal (to_string item) text) all

let compare left right = Int.compare (position left) (position right)
