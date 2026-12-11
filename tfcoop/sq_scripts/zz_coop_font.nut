// Written by make_hud_art.py: the name tag letter sheets intrface/TFC_font<tier>.png (Podkova-Regular.ttf), all laid out in
// canvas units: cells cellW x cellH, letters first..last, cols per row, in blocks of rows rows: block ((colour * vphases + down) *
// phases + across), colour 0 in sight / 1 behind a wall, across / down = the letter moved right / down by that
// many phases of a unit. adv = advance per letter; pad = outline room left of and above each letter; line =
// the letters' height. tiers / scales: the sheets' suffixes and their pixels per canvas unit.
::TFC_FONT <- { cellW = 12, cellH = 12, cols = 48, rows = 2, phases = 4, vphases = 4, first = 32, last = 126, pad = 1, line = 9,
    tiers = ["15", "22", "30", "45"], scales = [1.50, 2.25, 3.00, 4.50],
    adv = [2.000, 1.625, 2.688, 4.812, 3.562, 6.250, 5.688, 1.562, 1.750, 1.750, 3.250, 3.688, 1.750, 3.250, 1.750, 2.812, 4.812, 4.000, 4.375, 4.062, 4.438, 4.188, 4.438, 4.125, 4.250, 4.438, 1.625, 1.625, 3.750, 3.688, 3.750, 3.000, 6.062, 5.188, 4.438, 4.688, 5.250, 4.688, 4.500, 4.812, 5.812, 2.812, 4.062, 5.375, 4.500, 6.875, 5.812, 5.188, 4.438, 5.375, 4.938, 4.312, 4.812, 5.438, 5.375, 7.500, 5.375, 5.312, 4.250, 1.812, 2.812, 1.938, 3.750, 4.688, 2.312, 4.250, 4.188, 3.750, 4.500, 4.000, 2.812, 4.312, 4.875, 2.500, 2.000, 4.438, 2.375, 7.125, 5.000, 4.188, 4.500, 4.188, 3.438, 3.562, 2.938, 4.938, 4.750, 6.062, 4.688, 4.500, 3.625, 1.938, 2.312, 1.938, 3.750] };
