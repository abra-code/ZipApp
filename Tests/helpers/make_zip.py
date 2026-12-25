"""make_zip.py <archive> <entry-name>... - an archive with one small file per name.

Python's zipfile stores a name exactly as given and flags a non-ASCII one as
UTF-8, which is how Windows and most other tools write them."""
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1], "w") as archive:
    for name in sys.argv[2:]:
        archive.writestr(name, "x")
