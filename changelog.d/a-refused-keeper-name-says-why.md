### Fixed

- A Keeper name that is refused is answered with the rule it breaks. `/ctl up Foo` in the terminal said "keeper name is required" although a name was given; now it says that a name holds no capital letter. A settings change over the API says it as well.
