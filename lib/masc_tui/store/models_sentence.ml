open Masc_tui_core

type t = { urgent : bool; says : Say.t }

let calm ~ko ~en = { urgent = false; says = Say.make ~ko ~en }
let urgent ~ko ~en = { urgent = true; says = Say.make ~ko ~en }
