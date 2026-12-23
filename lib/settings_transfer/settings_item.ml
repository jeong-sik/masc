type t =
  | Groups
  | Runtime
  | Prompt_overrides
  | Identity_overrides
  | Skills
  | Keepers
  | Patches
  | Lane_addons
  | Lane_subscriptions
  | Repositories
  | Candle_policy
  | Live_parameters
  | Presets
  | Approval_modes
  | Channel_bindings
  | Schedules

(* The match is total, so a new constructor does not compile until it has a
   place in the write order. [all] is checked against it by the test suite. *)
let position = function
  | Groups -> 0
  | Runtime -> 1
  | Prompt_overrides -> 2
  | Identity_overrides -> 3
  | Skills -> 4
  | Keepers -> 5
  | Patches -> 6
  | Lane_addons -> 7
  | Lane_subscriptions -> 8
  | Repositories -> 9
  | Candle_policy -> 10
  | Live_parameters -> 11
  | Presets -> 12
  | Approval_modes -> 13
  | Channel_bindings -> 14
  | Schedules -> 15

let all =
  [ Groups
  ; Runtime
  ; Prompt_overrides
  ; Identity_overrides
  ; Skills
  ; Keepers
  ; Patches
  ; Lane_addons
  ; Lane_subscriptions
  ; Repositories
  ; Candle_policy
  ; Live_parameters
  ; Presets
  ; Approval_modes
  ; Channel_bindings
  ; Schedules
  ]

let to_string = function
  | Groups -> "groups"
  | Runtime -> "runtime"
  | Prompt_overrides -> "prompt_overrides"
  | Identity_overrides -> "identity_overrides"
  | Skills -> "skills"
  | Keepers -> "keepers"
  | Patches -> "patches"
  | Lane_addons -> "lane_addons"
  | Lane_subscriptions -> "lane_subscriptions"
  | Repositories -> "repositories"
  | Candle_policy -> "candle_policy"
  | Live_parameters -> "live_parameters"
  | Presets -> "presets"
  | Approval_modes -> "approval_modes"
  | Channel_bindings -> "channel_bindings"
  | Schedules -> "schedules"

let of_string text = List.find_opt (fun item -> String.equal (to_string item) text) all

let selected_by_default = function
  | Groups
  | Runtime
  | Prompt_overrides
  | Identity_overrides
  | Skills
  | Keepers
  | Patches
  | Lane_addons
  | Lane_subscriptions
  | Repositories
  | Candle_policy
  | Live_parameters -> true
  | Presets | Approval_modes | Channel_bindings | Schedules -> false

let compare left right = Int.compare (position left) (position right)
