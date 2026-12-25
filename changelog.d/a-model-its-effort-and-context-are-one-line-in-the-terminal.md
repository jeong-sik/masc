### Added

- In the terminal, the search for a model also reads an effort typed after the name, such as `sol high`. For the first model of a new order it reads the context limit of the order too, such as `sol high 200k`, and for a model nobody describes it reads the size of its context, which was asked for in a second step. A model that does not take what was typed is not offered, and the list says why. With the service in front, as in `codex gpt-nova-7 high 300k`, a model the list does not have comes first.
