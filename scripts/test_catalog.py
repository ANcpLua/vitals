"""docs/architecture.yml is the only source of names, and the code follows it.

A button with a name that the catalog does not list for its file fails here, and so does an
entry whose quoted code is gone, or a window that is called something else in the menu.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'Sources/vitals'
CATALOG = (ROOT / 'docs/architecture.yml').read_text()
HELP = 'Add or change the name in docs/architecture.yml first, then use it here.'

# macOS' python3 has no YAML reader, so the entries this check reads keep to one line each.
USES = re.findall(r"^      - \{window: (.+?), file: (\S+), code: '(.+)'\}$", CATALOG, re.M)
LITERAL = re.compile(r'"((?:\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)|\\.|[^"\\])*)"')
# What makes a button, and after it the rest of its line.
BUTTON = re.compile(r'(?:\b(?:Button|MailQueueButton|PillButton|FlashLabel|Toggle|NSMenuItem|action|setContent|setTitle)\(|'
                    r'\bNSButton\(title: |[bB]utton\.title = |withTitle: |label:\s*\{\s*Label\()([^\n]*)')
# Arguments that are not a name: symbols, keys, help, and what the button does.
NO_NAME = re.compile(r'(?:systemImage|help|keyEquivalent|symbol): .*?(?=, \w+: |$)|\{.*$')


def sources():
    for path in sorted(APP.rglob('*.swift')):
        if not re.search(r'(Checks|Preview|PreviewCommands)\.swift$', path.name):
            yield path


def code_of(path):
    return re.sub(r'^\s*//.*$', '', path.read_text(), flags=re.M)


def names(code):
    for rest in BUTTON.findall(code):
        for name in LITERAL.findall(NO_NAME.sub('', rest)):
            if re.search(r'[A-Za-z]', name) and ' · ' not in name:    # with one it is a state
                yield name


class Catalog(unittest.TestCase):
    def test_every_quote_is_in_the_code(self):
        self.assertEqual(len(USES), CATALOG.count('- {window: '), 'an entry of the catalog is not on one line')
        gone = [f'{file}: {code}' for _, file, code in USES if code not in code_of(APP / file)]
        self.assertFalse(gone, 'The catalog quotes code that is gone.')

    def test_every_button_is_in_the_catalog(self):
        listed = {}
        for _, file, code in USES:
            listed.setdefault(file, set()).update(LITERAL.findall(code))
        new = []
        for path in sources():
            file = path.relative_to(APP).as_posix()
            new += [f'{file}: {name}' for name in names(code_of(path)) if name not in listed.get(file, ())]
        self.assertFalse(new, HELP)

    def test_windows_have_the_names_of_the_catalog(self):
        section = CATALOG.split('\nfeatures:\n')[1].split('\nlabel_rules:\n')[0]
        listed = set(re.findall(r'^  ([\w-]+):\n    name: (.+)\n    caption: (.+)$', section, re.M))
        entry = re.compile(r'LauncherEntry\(\s*id: "([^"\\]+)",\s*name: "([^"]+)",\s*caption: "([^"]+)"')
        found = {match for path in sources() for match in entry.findall(code_of(path))}
        # Agents and the adapters have no fixed button in the grid.
        listed = {match for match in listed if match[0] not in ('agents', 'adapter')}
        self.assertEqual(sorted(found), sorted(listed), HELP)

    def test_windows_have_the_keys_of_the_catalog(self):
        section = CATALOG.split('\nfeatures:\n')[1].split('\nlabel_rules:\n')[0]
        listed = re.findall(r'^  ([\w-]+):\n    name: (.+)\n    caption: .+\n    key: ⌃⇧(.)$', section, re.M)
        code = (ROOT / 'Sources/VitalsCore/WindowKey.swift').read_text()
        found = re.findall(r'WindowKey\("([^"]+)", "([^"]+)", "(.)"', code)
        self.assertEqual(sorted(found), sorted(listed), HELP)

    def test_a_name_of_its_own_is_noticed(self):
        self.assertEqual(list(names('Button("Reveal") {}\nLabel("tray", systemImage: "x")')), ['Reveal'])
        self.assertEqual(list(names('PillButton(symbol: "doc", title: "Go", accessibility: "Go there")')), ['Go', 'Go there'])


if __name__ == '__main__':
    unittest.main()
