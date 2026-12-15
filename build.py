from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

root = Path(__file__).resolve().parent
target = root / 'dist' / 'BookRelay-calibre.zip'
target.parent.mkdir(exist_ok=True)
with ZipFile(target, 'w', ZIP_DEFLATED) as archive:
    archive.writestr('plugin-import-name-bookrelay.txt', '')
    for name in ('__init__.py', 'action.py', 'core.py'):
        archive.write(root / 'calibre_plugin' / name, name)
print(target)
