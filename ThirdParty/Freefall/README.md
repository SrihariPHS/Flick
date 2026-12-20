Source https://github.com/walidboulanouar/freefall/tree/67d375713405aab12cea4bc5eadab121d822af71/app/Sources
Copyright (c) 2026 Freefall contributors. MIT, see LICENSE.
Audio.swift and PermissionAdvance.swift are from FreefallClient. ControlPermission.swift is from FreefallCore. Flick uses the audio callback watchdog, hardware format selection and permission helpers, with its own recognizer, reconnect and playback logic.

freefall/ contains the upstream instant command parser, key parser, platform and link validation from src/freefall at the same revision. commands.py is reduced to the two required constants and quote function, and act/__init__.py is empty. Flick allows only selected browser navigation shortcuts and never dispatches arbitrary Freefall commands.
