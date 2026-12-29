### Changed

- Words that a person leaves on a draft in Design Studio reach the Keeper that drew it at once, as
  that person's message in their conversation. Before, they stayed on the picture until somebody
  also sent a revision request or the Keeper read the design again. Words on the drafts of a
  question that waits go along with its answer. A Keeper that ends the question first hears them
  from `design_show`.
- Such words are about the element that the person picked at that place, such as the whole card
  around a label, and no longer always about the innermost one. The message has its address, such
  as `slow-bread/4#e12`, which `design_read` and `design_look` take.
