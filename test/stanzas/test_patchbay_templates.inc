; The patch templates this build ships read and save as patches do, ship
; turned off, start every cable from a jack a producer rings, are read in
; place rather than seeded into a workspace, and are offered on
; Query.patchbay with the files they refuse. make-and-review is walked
; through the routing engine. The binary carries the templates; deps names
; their folder so that a pull request that changes one runs this suite.
; The radio is installed from its folder, so its declaration is read there.
(test
 (name test_patchbay_templates)
 (modules test_patchbay_templates)
 (deps (source_tree ../config/patch-templates) ../addons/radio/lane.toml
       (glob_files ../addons/radio/schemas/*.json) (source_tree ../addons/radio/skills))
 (libraries masc_test_deps masc.patchbay masc.patchbay_stage masc.panel_core
            masc.outside_text_laws unix))
