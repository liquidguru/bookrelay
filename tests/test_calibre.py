from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import Mock
import importlib.util
import os
import time

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('core', ROOT / 'calibre_plugin/core.py')
core = importlib.util.module_from_spec(spec)
spec.loader.exec_module(core)


class SenderTests(TestCase):
    def setUp(self):
        temp = TemporaryDirectory(dir=ROOT)
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)

    def test_unconfigured_inbox(self):
        for inbox in ('', '   '):
            result = core.send(None, [1], inbox, None)
            self.assertIn('Set the inbox folder', result)
            self.assertIn('Preferences → Plugins → BookRelay → Customize', result)

    def test_priority(self):
        for i, fmt in enumerate(core.FORMATS):
            self.assertEqual(core.preferred(reversed(core.FORMATS[i:])), fmt)
        self.assertIsNone(core.preferred(['TXT', 'ZIP']))

    def test_names(self):
        name = core.filename('CON.Über: ?/文' + '📕' * 200, 'A\\B*<"|>\n', 'EPUB')
        self.assertTrue(core.OWN.fullmatch(name))
        self.assertTrue(name.startswith('_CON.Über'))
        self.assertIn('文📕', name)
        self.assertLess(len((name + '.tmp').encode()), 255)
        self.assertIsNone(core.INVALID.search(name))
        self.assertNotEqual(core.filename('a', 'b', 'PDF'), core.filename('a', 'b', 'PDF'))

    def test_batch(self):
        db = Mock()
        db.get_metadata.side_effect = lambda n: SimpleNamespace(title=str(n), authors=['A', 'B'])
        db.formats.side_effect = [('PDF', 'epub'), ('TXT',)]
        db.format.return_value = BytesIO(b'original')

        def embed(out, mi, fmt):
            self.assertEqual([p.suffix for p in self.folder.iterdir()], ['.tmp'])
            self.assertEqual(out.read(), b'original')
            self.assertEqual((mi.title, fmt), ('1', 'epub'))
            out.write(b' metadata')

        started = time.time()
        result = core.send(db, [1, 2], str(self.folder), embed)
        self.assertIn('Sent 1 of 2', result)
        self.assertIn('2 — no supported format', result)
        db.format.assert_called_once_with(1, 'EPUB', as_file=True)
        book, = self.folder.iterdir()
        self.assertTrue(book.name.startswith('1 - A & B ['))
        self.assertEqual(book.read_bytes(), b'original metadata')
        self.assertGreaterEqual(book.stat().st_mtime, started - 2)

    def test_failure_leaves_no_partial(self):
        with self.assertRaises(OSError):
            core.publish(self.folder, 'a', 'b', 'PDF', BytesIO(b'x'), Mock(side_effect=OSError))
        self.assertEqual(list(self.folder.iterdir()), [])
        self.assertIn('unreachable', core.send(None, [], str(self.folder / 'missing'), None))

    def test_retention(self):
        now = int(time.time())
        expired = 'Book - Writer [abc12345].epub'
        keep = ['a.pdf', expired + '.tmp', 'A - B [deadbeef].txt',
                'A - B [1234567z].pdf', 'A - B [deadbeef].cbz']
        for name in [expired, *keep]:
            path = self.folder / name
            path.touch()
            when = now - core.AGE - (name != keep[-1])
            os.utime(path, (when, when))
        core.prune(self.folder, now)
        self.assertCountEqual([p.name for p in self.folder.iterdir()], keep)
