"""Exercise the Arq skill script against a fixture of Arq's agent databases."""

import datetime as dt
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import unicodedata
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'claude/.claude/skills/arq/scripts/arq'
PLAN = '88956E72-0000-0000-0000-000000000000'
FOLDER = '0202DFBD-0000-0000-0000-000000000000'

SCHEMA = '''
CREATE TABLE backup_records (id INTEGER PRIMARY KEY, backup_folder_uuid TEXT, relative_path TEXT,
  date_created DATETIME, is_complete INTEGER, contained_files_count INTEGER, item_size INTEGER);
CREATE TABLE backup_record_tree_refs (backup_record_id INTEGER, referred_to_tree_id INTEGER);
CREATE TABLE names (id INTEGER PRIMARY KEY, name TEXT UNIQUE);
CREATE TABLE tree_tree_refs (referring_tree_id INTEGER, name_id INTEGER, referred_to_tree_id INTEGER);
CREATE TABLE packed_blobs (id INTEGER PRIMARY KEY, blob_identifier TEXT, length INTEGER);
CREATE TABLE tree_packed_blob_refs (referring_tree_id INTEGER, name_id INTEGER, blob_index INTEGER,
  referred_to_packed_blob_id INTEGER);
CREATE TABLE unpacked_blobs (id INTEGER PRIMARY KEY, blob_identifier TEXT, length INTEGER);
CREATE TABLE tree_unpacked_blob_refs (referring_tree_id INTEGER, name_id INTEGER, blob_index INTEGER,
  referred_to_unpacked_blob_id INTEGER);
'''


def at(day, hour=20):
    return dt.datetime(2026, 11, day, hour, 0).timestamp()


class ArqTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix='arq-')
        self.addCleanup(directory.cleanup)
        self.agent = Path(directory.name).resolve() / 'ArqAgent'
        self.home = Path(directory.name).resolve() / 'home'
        (self.home / 'docs').mkdir(parents=True)

        self.agent.mkdir()
        server = sqlite3.connect(self.agent / 'server.db')
        server.execute('CREATE TABLE backup_plans (id INTEGER PRIMARY KEY, active INTEGER, json TEXT)')
        server.execute('INSERT INTO backup_plans (active, json) VALUES (1, ?)', (json.dumps({
            'planUUID': PLAN,
            'backupFolderPlansByUUID': {FOLDER: {'localPath': str(self.home)}},
        }),))
        server.commit()

        cache = self.agent / 'cache.noindex/backups/1' / PLAN
        cache.mkdir(parents=True)
        self.db = sqlite3.connect(cache / 'backupset.db')
        self.db.executescript(SCHEMA)
        self.trees = 0
        self.db.executemany('INSERT INTO packed_blobs VALUES (?, ?, ?)', [
            (1, 'aaaa', 10), (2, 'bbbb', 20), (3, 'cccc', 30), (9, 'meta', 196)])
        self.db.execute("INSERT INTO unpacked_blobs VALUES (1, 'big0', 300000)")

        # Four backups. a.txt changes, disappears, then comes back with its first content;
        # b.txt exists only in the second; big.bin is stored unpacked in the last.
        self.backup(1, at(1), {'docs': {'a.txt': [1], 'a.txt/xattrs': [9]}})
        self.backup(2, at(2), {'docs': {'a.txt': [2], 'b.txt': [3]}})
        self.backup(3, at(3), {'docs': {}})
        self.backup(4, at(4), {'docs': {'a.txt': [1], 'big.bin': 'unpacked'}})
        self.db.commit()

    def name(self, name):
        self.db.execute('INSERT OR IGNORE INTO names (name) VALUES (?)', (name,))
        return self.db.execute('SELECT id FROM names WHERE name = ?', (name,)).fetchone()[0]

    def tree(self, contents):
        self.trees += 1
        tree = self.trees
        for name, value in contents.items():
            if isinstance(value, dict):
                self.db.execute('INSERT INTO tree_tree_refs VALUES (?, ?, ?)',
                                (tree, self.name(name), self.tree(value)))
            elif value == 'unpacked':
                self.db.execute('INSERT INTO tree_unpacked_blob_refs VALUES (?, ?, 0, 1)', (tree, self.name(name)))
            else:
                for index, blob in enumerate(value):
                    self.db.execute('INSERT INTO tree_packed_blob_refs VALUES (?, ?, ?, ?)',
                                    (tree, self.name(name), index, blob))
        return tree

    def backup(self, record, created, contents):
        self.db.execute('INSERT INTO backup_records VALUES (?, ?, ?, ?, 1, 2, 1000)',
                        (record, FOLDER, f'/{record}.backuprecord', created))
        self.db.execute('INSERT INTO backup_record_tree_refs VALUES (?, ?)', (record, self.tree(contents)))

    def arq(self, *args, ok=True):
        result = subprocess.run([str(SCRIPT), *args], capture_output=True, text=True, cwd=self.home,
                                env=dict(os.environ, ARQ_AGENT_DIR=str(self.agent)))
        self.assertEqual(result.returncode == 0, ok, result.stderr)
        return result.stdout if ok else result.stderr

    def rows(self, output):
        return [line.split() for line in output.splitlines()[1:]]

    def test_versions_groups_runs_of_identical_content(self):
        rows = self.rows(self.arq('versions', 'docs/a.txt'))
        self.assertEqual([(r[0], r[2], r[4]) for r in rows],
                         [('2026-11-01', '2026-11-01', '1'), ('2026-11-02', '2026-11-02', '1'),
                          ('2026-11-03', '2026-11-03', '1'), ('2026-11-04', '2026-11-04', '1')])
        self.assertEqual(rows[2][-1], '(absent)')
        self.assertEqual(rows[0][-1], rows[3][-1])  # the same content gets the same id
        self.assertNotEqual(rows[0][-1], rows[1][-1])
        self.assertEqual([rows[0][-2], rows[1][-2]], ['10', '20'])  # xattrs are not counted

    def test_versions_skips_backups_before_the_file_existed(self):
        rows = self.rows(self.arq('versions', str(self.home / 'docs/b.txt')))
        self.assertEqual([(r[0], r[-1]) for r in rows][1:], [('2026-11-03', '(absent)')])
        self.assertEqual(rows[0][0], '2026-11-02')

    def test_versions_reads_unpacked_blobs(self):
        rows = self.rows(self.arq('versions', 'docs/big.bin'))
        self.assertEqual([(r[0], r[-2]) for r in rows], [('2026-11-04', '300000')])

    def test_versions_rejects_paths_outside_the_backup(self):
        self.assertIn('not inside a backed-up folder', self.arq('versions', '/etc/hosts', ok=False))
        self.assertIn('none of the 4 backups', self.arq('versions', 'docs/nope.txt', ok=False))

    def test_find_lists_paths_from_any_backup(self):
        rows = self.rows(self.arq('find', '*.TXT'))
        self.assertEqual([(r[0], r[2], r[3:]) for r in rows], [
            ('2026-11-04', str(self.home / 'docs/a.txt'), []),
            ('2026-11-02', str(self.home / 'docs/b.txt'), ['(gone)']),
        ])
        self.assertIn(str(self.home / 'docs/'), self.arq('find', 'docs'))

    def test_ls_shows_a_folder_in_a_given_backup(self):
        self.assertEqual(self.arq('ls', 'docs').split()[-4:], ['10', 'a.txt', '300000', 'big.bin'])
        self.assertEqual(self.arq('ls', 'docs', '--at', '2026-11-02').split()[-4:],
                         ['20', 'a.txt', '30', 'b.txt'])
        self.assertEqual(self.arq('ls', '.', '--at', '2026-11-03 21:00').split()[-1], 'docs/')
        self.assertIn('no backup at or before', self.arq('ls', 'docs', '--at', '2026-10-01', ok=False))

    def test_accented_names_match_in_either_unicode_form(self):
        # The index holds the decomposed form (as the Mac stores it); what is typed is precomposed.
        decomposed = unicodedata.normalize('NFD', 'Salário Funcionárias.numbers')
        self.backup(5, at(5), {unicodedata.normalize('NFD', 'Fotos ação'): {decomposed: [3]}})
        self.db.commit()

        rows = self.rows(self.arq('versions', 'Fotos ação/Salário Funcionárias.numbers'))
        self.assertEqual([(r[0], r[-2]) for r in rows], [('2026-11-05', '30')])
        self.assertIn('Funcion', self.arq('find', '*salário*'))
        self.assertIn('30', self.arq('ls', 'Fotos ação'))

    def test_records_lists_the_backups(self):
        rows = self.rows(self.arq('records', '--limit', '2'))
        self.assertEqual([r[0] for r in rows], ['2026-11-03', '2026-11-04'])


if __name__ == '__main__':
    unittest.main()
