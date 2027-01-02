(** The Mac Apps Lane Add-on worker, run as [masc-addon-worker mac-apps]. A
    Keeper sees the windows of the Mac that masc runs on and does steps in
    them. *)

module Active = Active
module Aim = Aim
module Answer = Answer
module Apps = Apps
module Clock = Clock
module Desk = Desk
module Ending = Ending
module Eye = Eye
module Hand = Hand
module Hands = Hands
module Keys = Keys
module Looks = Looks
module Menus = Menus
module Part = Part
module Run = Run
module Session = Session
module Steps = Steps
module Tools = Tools
module Tree = Tree
module Typing = Typing
module View = View
module Windows = Windows
module Words = Words
module Worker = Worker

type options

val options_of_args : string list -> (options, string) result
(** What follows the name of the worker in [command] of [lane.toml] and in
    [arguments] of a declaration. *)

val run : options -> Eio_unix.Stdenv.base -> unit
(** Serves the host on stdin and stdout until it closes them or sends SIGTERM,
    and ends the program then. What becomes of a run that goes on is in
    {!Ending}. *)

val asks_for_the_keyboard : string
(** The worker starts its own program with this one argument to hear what the keys
    of this Mac write now, and calls {!tell_the_keyboard} there. *)

val tell_the_keyboard : unit -> unit
