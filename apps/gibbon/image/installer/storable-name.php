<?php
// storable-name.php: prints the name on its stdin as Gibbon's tables can hold it (release 5.0.6, D506-26). They hold no
// character above U+FFFF (utf8mb3), and MySQL cuts a text at the first one and says nothing: "🎉 Ada" became an empty
// name, and "Acme 🎉 School" became "Acme". So an emoji goes out, whole when it is joined from several, and so does a rare
// character that Gibbon can't hold either. The rest of the name stays. A name with none of them is printed as it came.
// Brackets that hold nothing else go with it: "School (🎉)" is "School". One space takes the place of what went out where
// the customer typed one beside it ("Ada 🎉 Lee"), and between two letters or digits ("Acme🎉School"), but not where
// Chinese or Japanese is, which has no spaces: "山𠮷田" is "山田". None at the edge of a name or of its brackets, and none
// before a comma or a full stop that followed the emoji: "Hi 🎉, all" is "Hi, all".
// Run by gibbon_storable_names (install-record.sh), as root and with php -n.
$name = (string) stream_get_contents(STDIN);
$symbol = '[\x{2190}-\x{2BFF}]';
$emoji = "(?:$symbol\\x{FE0F}?\\x{200D})*[\\x{10000}-\\x{10FFFF}](?:\\x{200D}$symbol|[\\x{200D}\\x{FE0E}\\x{FE0F}\\x{20E3}])*";
$out = "(?:$emoji|\\((?:\\s*$emoji)+\\s*\\)|\\[(?:\\s*$emoji)+\\s*\\]|（(?:\\s*$emoji)+\\s*）)";
$letter = '(?![\p{Han}\p{Hiragana}\p{Katakana}ー\x{FE00}-\x{FE0F}\x{20D0}-\x{20FF}])[\p{L}\p{M}\p{N}]';
$kept = preg_replace_callback("/(\\s*)$out(?:\\s*$out)*(\\s*)/u", function ($m) use ($name, $letter) {
    $before = substr($name, 0, $m[0][1]);
    $after = substr($name, $m[0][1] + strlen($m[0][0]));
    if ($before === '' || $after === '' || preg_match('/\p{Ps}\z/u', $before) || preg_match('/^\p{Pe}/u', $after)) return '';
    if ($m[2][0] === '' && preg_match('/^[,.;:!?、。，．；：！？]/u', $after)) return '';
    if ($m[1][0] . $m[2][0] !== '') return ' ';
    return preg_match("/$letter\\z/u", $before) && preg_match("/^$letter/u", $after) ? ' ' : '';
}, $name, -1, $count, PREG_OFFSET_CAPTURE);
echo $kept === null || $kept === $name ? $name : trim($kept);
