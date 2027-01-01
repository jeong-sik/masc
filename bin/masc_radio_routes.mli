val main : string list -> int
(** Arguments following [radio-patchbay --routes]. Read the installation's
    possible listeners from TOML without starting the station. Each enabled
    patch wired to the exact output contributes its direct inputs, canonical
    digest and the walks reported by {!Patchbay_loop.walks_asked}. Other
    inputs may receive the question without answering it. A dynamic gate can
    still close when a script arrives. A runtime lane or a read failure
    prints no configuration and exits 1. *)
