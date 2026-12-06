import string

keys = [*string.ascii_lowercase, *string.digits,
        'minus', 'equal', 'left_bracket', 'right_bracket', 'backslash',
        'semicolon', 'apostrophe', 'grave', 'comma', 'period', 'slash', 'space']
for mods in ('ctrl+alt+super', 'ctrl+alt+super+shift'):
    for key in keys:
        print(f'map {mods}+{key} discard_event')
