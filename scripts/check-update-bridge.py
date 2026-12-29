"""Check migration compatibility after Sparkle has verified the feed signature."""
import sys
from xml.etree import ElementTree as ET

NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def read_item(path):
    item, = ET.parse(path).findall("channel/item")
    return item


def check(previous, current, tag, url, size):
    old = read_item(previous)
    new = read_item(current)
    archive, = new.findall("enclosure")
    if (new.findtext(NS + "shortVersionString") != tag.removeprefix("v")
            or archive.get("url") != url or archive.get("length") != size
            or not archive.get(NS + "edSignature")):
        raise ValueError("Signed feed does not match the published disk image")
    if int(new.findtext(NS + "version")) <= int(old.findtext(NS + "version")):
        raise ValueError("Migration build must be newer than the legacy build")
    if new.findtext(NS + "hardwareRequirements") != old.findtext(NS + "hardwareRequirements"):
        raise ValueError("Migration architecture changed")
    def minimum(item):
        return tuple(map(int, item.findtext(NS + "minimumSystemVersion").split(".")))
    if minimum(new) > minimum(old):
        raise ValueError("Migration release must still support the oldest supported macOS")


if __name__ == "__main__":
    check(*sys.argv[1:])
