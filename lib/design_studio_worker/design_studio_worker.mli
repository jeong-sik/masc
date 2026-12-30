(** The Design Studio Lane Add-on worker, run as
    [masc-addon-worker design-studio --state-dir DIR].

    Keepers draw pages here and change them. What they say is kept as numbered
    drafts, and the engine in the package draws and measures them. *)

module Address = Design_studio_address
module By_a_person = Design_studio_by_a_person
module Bytes = Design_studio_bytes
module Carried = Design_studio_carried
module Decides = Design_studio_decides
module Designs = Design_studio_designs
module Drafts = Design_studio_drafts
module Drawings = Design_studio_drawings
module Engine = Design_studio_engine
module Exports = Design_studio_exports
module Fonts = Design_studio_fonts
module Foundation = Design_studio_foundation
module Hand = Design_studio_hand
module Jobs = Design_studio_jobs
module Judge = Design_studio_judge
module Kit = Design_studio_kit
module Mix = Design_studio_mix
module Names = Design_studio_names
module Operator = Design_studio_operator
module Pieces = Design_studio_pieces
module Ports = Design_studio_ports
module Protocol = Design_studio_protocol
module Releases = Design_studio_releases
module Reply = Design_studio_reply
module Report = Design_studio_report
module Rounds = Design_studio_rounds
module State = Design_studio_state
module Store = Design_studio_store
module Tools = Design_studio_tools
module Words = Design_studio_words

type options

val options_of_args : string list -> (options, string) result
(** [Error] is what to tell the person who started it. *)

val run : options -> Eio_unix.Stdenv.base -> unit
(** Serves over stdio until the host closes it. *)
