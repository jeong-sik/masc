### Fixed

- `/ctl up Foo` in the terminal said "keeper name is required" although a name was given. Now it says that the name must be lowercase, and why. A settings request over the API that names such a Keeper gives the same reason.
- A file sent to a Keeper over the API goes to the model as what its media type says. A PDF sent with `"type": "image"` was taken for a picture, so the Keeper never read it. A recording sent as a `document` under a media type the server does not know, such as `audio/aac`, is now refused with the advice to send it as `audio`.
