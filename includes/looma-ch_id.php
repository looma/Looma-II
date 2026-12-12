<?php
/*
Filename: includes/looma-ch_id.php
Description: THE chapter ID (ch_id) pattern. All PHP and JS code uses this one copy.

    A ch_id is: grade (1-12) + subject code + two digits + optional "." and two digits
    Examples:   5M01   9SS02.09   12H05.01   3SF07

    Subject codes: EN English, SF Serofero, SS Social Studies, S Science, M Math, N Nepali, H Health

    Match groups: 1 = grade, 2 = subject, 3 = first two digits, 4 = optional ".NN" (or empty)
        e.g. "8N01.04" gives "8", "N", "01", ".04"

    CH_ID_PATTERN has no delimiters and no anchors, so that each user can add them:
        PHP: CH_ID_REGEX                   - a whole, valid ch_id
        JS:  LOOMA.CH_IDexact              - a whole, valid ch_id
             LOOMA.CH_IDregex              - find a ch_id inside other text (word boundaries)
    includes/js-includes.php sends CH_ID_PATTERN to JS as LOOMA_CH_ID_PATTERN.

    Longer subject codes come first (SF, SS before S) so that a search inside text is unambiguous.

    Exceptions in some code files that keep their own pattern: prefix() in includes/looma-utilities.php,
    js/looma-dictionary-autogen-editor.js, and the mongosh scripts in "looma shell scripts/".
*/

define('CH_ID_PATTERN', '([1-9]|1[0-2])(EN|SF|SS|S|M|N|H)([0-9]{2})(\.[0-9]{2})?');
define('CH_ID_REGEX',   '/^' . CH_ID_PATTERN . '$/');
