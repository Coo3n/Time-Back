from pathlib import Path
import tempfile
import unittest
from windows.catalog import discover_steam_games

class SteamCatalogTests(unittest.TestCase):
    def test_multiple_libraries_and_only_installed_safe_paths(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder) / 'Steam'
            second = Path(folder) / 'Other Library'
            for library in (root, second):
                (library / 'steamapps/common').mkdir(parents=True)
            (root / 'steamapps/libraryfolders.vdf').write_text('"path" "' + str(second) + '"')
            (second / 'steamapps/common/Game One').mkdir()
            (second / 'steamapps/appmanifest_1.acf').write_text('"name" "Game One" "installdir" "Game One"')
            (root / 'steamapps/appmanifest_2.acf').write_text('"name" "Missing Game" "installdir" "Missing"')
            (root / 'steamapps/appmanifest_3.acf').write_text('"name" "Bad Path" "installdir" ".."')
            self.assertEqual(discover_steam_games([root]), [(str((second / 'steamapps/common/Game One').resolve()), 'Game One')])
