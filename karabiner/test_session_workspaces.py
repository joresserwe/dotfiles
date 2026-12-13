import json
import unittest
from pathlib import Path

RULES = json.loads(Path(__file__).with_name("karabiner.json").read_text())["profiles"][0][
    "complex_modifications"
]["rules"]
MANIPULATORS = [m for rule in RULES for m in rule["manipulators"]]
CHANNEL = "/usr/bin/notifyutil -p com.dotfiles.aerospace-sessions."


def outputs(manipulator):
    to = manipulator.get("to", [])
    return [to] if isinstance(to, dict) else to


class SessionWorkspaces(unittest.TestCase):
    def test_option_tracks_remote_f13(self):
        option, = (m for m in MANIPULATORS if m["from"].get("key_code") == "left_option"
                   and {"key_code": "f13"} in outputs(m))
        self.assertIn({"set_variable": {"name": "rustdesk_option", "value": 1, "key_up_value": 0}},
                      outputs(option))
        self.assertEqual(option["from"]["modifiers"], {"optional": ["any"]})

    def test_workspace_bindings(self):
        actual = {}
        for m in MANIPULATORS:
            commands = [event.get("shell_command", "") for event in outputs(m)]
            if not any(c.startswith((CHANNEL + "workspace-", CHANNEL + "move-", CHANNEL + "focus-")) for c in commands):
                continue
            self.assertIn({"type": "frontmost_application_if",
                           "bundle_identifiers": [r"^com\.carriez\.rustdesk$"]}, m["conditions"])
            self.assertEqual({c["name"]: c["value"] for c in m["conditions"] if c["type"] == "variable_if"},
                             {"rustdesk_grab": 1, "rustdesk_option": 1, "rustdesk_picking": 0, "rustdesk_hyper": 0})
            mods = m["from"]["modifiers"]
            self.assertFalse(mods.get("optional"))
            chord = m["from"]["key_code"], frozenset(mods["mandatory"])
            self.assertNotIn(chord, actual)
            actual[chord] = commands
        expected = {}
        for key in "hjklnp1234567890":
            action = "focus-" if key in "hjkl" else "workspace-"
            expected[key, frozenset(["control"])] = [CHANNEL + action + key]
            expected[key, frozenset(["control", "shift"])] = [CHANNEL + "move-" + key]
        self.assertEqual(actual, expected)


if __name__ == "__main__":
    unittest.main()
