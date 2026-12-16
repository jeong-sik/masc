; What the routing engine answers for one event when it keeps nothing between
; events: a quorum names its members from the event id or names none, a
; condition on a cable answers three ways, a Gate and a Switch pass the event
; on within their patch, and a schedule tick reaches only its own Keeper.
(test
 (name test_patchbay_stateless_routing)
 (modules test_patchbay_stateless_routing)
 (libraries alcotest masc.patchbay masc.patchbay_stage masc.patchbay_loop_laws))
