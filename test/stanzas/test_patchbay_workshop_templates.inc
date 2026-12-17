; The production templates that carry desks (concept-page-workshop and
; op-ed-desk), walked through the routing engine as they ship: which desk
; each step wakes and through which cable, that every cable rings in the
; walk, and what each desk asks of its seat and carries as checks.
(test
 (name test_patchbay_workshop_templates)
 (modules test_patchbay_workshop_templates)
 (libraries masc_test_deps masc.failure_progress_laws masc.patchbay
  masc.patchbay_stage))
