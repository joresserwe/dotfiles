[
  "MainFormPosition",
  "MainFormSize",
  "ScreenRecordRegion",
  "MagnifierPixelCount",
  "ToolbarPosition",
  "IsWindowMaximized",
  "WindowWidth",
  "WindowHeight",
  "WindowX",
  "WindowY",
  "TopToolbarOffsetX",
  "TopToolbarOffsetY"
] as $keys
| $live[0] as $l
| reduce ($l | paths(type != "object" and type != "array") | select(.[-1] | IN($keys[]))) as $p (.;
    if (getpath($p[:-1]) | type) == "object" then setpath($p; $l | getpath($p)) else . end)
