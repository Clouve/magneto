<?php
// Prints the time zone a new Gibbon gets, from the launch form's field (GIBBON_TIMEZONE; release 5.0.4, D504-50).
// Gibbon's attendance, timetable and scheduled mail follow it. The form fills the field with the browser's own zone, and
// it is a plain text field that the school can change. So:
//   - only a name on the list that Gibbon's System Settings page shows is given. A name that isn't on it couldn't be
//     shown there, and the page would save another zone over it;
//   - an old name becomes today's (browsers still say Asia/Calcutta and Europe/Kiev), by the links in the system's own
//     zone data, and each name of UTC becomes UTC. EST and MST are New York's and Denver's: the links give Panama's and
//     Phoenix's, which have no summer time, so a school there would be an hour off for most of the year;
//   - the letters' case and spaces don't matter, and a city alone is enough: "london" is Europe/London, "New York"
//     America/New_York (no two names on the list end in the same city).
// Anything else falls back to the default, with a line in the container's log.
$default = 'America/Los_Angeles';
$typed = trim((string) getenv('GIBBON_TIMEZONE'));
$name = str_replace(' ', '_', strtolower($typed));
$known = [];
foreach (DateTimeZone::listIdentifiers() as $zone) {
    $parts = explode('/', strtolower($zone));
    $known[end($parts)] = $known[strtolower($zone)] = $zone;
}
$known['etc/utc'] = $known['etc/gmt'] = 'UTC';
$known += ['est' => 'America/New_York', 'mst' => 'America/Denver'];
foreach (@file('/usr/share/zoneinfo/tzdata.zi') ?: [] as $line) {
    // "L Asia/Kolkata Asia/Calcutta": the name of today, then the old one
    if (preg_match('/^L (\S+) (\S+)$/', trim($line), $link) && isset($known[strtolower($link[1])])) {
        $known += [strtolower($link[2]) => $known[strtolower($link[1])]];
    }
}
if (!isset($known[$name]) && $typed != '') {
    fwrite(STDERR, '⚠ Warning: GIBBON_TIMEZONE '.json_encode($typed, JSON_INVALID_UTF8_SUBSTITUTE | JSON_UNESCAPED_SLASHES)." isn't a time zone that Gibbon lists, so a new site gets $default. An administrator changes it in Gibbon, under Admin, System Admin, System Settings\n");
}
echo $known[$name] ?? $default, "\n";
