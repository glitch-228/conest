"""Check the merged manifest of the dedicated lab APK before artifact upload."""
import sys
import xml.etree.ElementTree as ET

PACKAGE = 'dev.conest.conest.debug.transportlab'
ANDROID = '{http://schemas.android.com/apk/res/android}'


def verify(xml):
    root = ET.fromstring(xml)
    app, = root.findall('application')
    if (root.get('package') != PACKAGE or ANDROID + 'sharedUserId' in root.attrib
            or app.get(ANDROID + 'allowBackup') != 'false'
            or app.get(ANDROID + 'debuggable') != 'true'):
        raise ValueError('Expected an isolated debug package without backup')
    main, = [a for a in app.findall('activity')
             if a.get(ANDROID + 'name') == 'dev.conest.conest.MainActivity']
    if main.get(ANDROID + 'exported') != 'true' or main.findall('intent-filter'):
        raise ValueError('Expected explicit lab activity only')
    if any(a.get(ANDROID + 'name', '').endswith('.ConestBootReceiver')
           for a in app.findall('receiver')):
        raise ValueError('Unexpected automatic boot receiver')
    if any(not a.get(ANDROID + 'authorities', '').startswith(PACKAGE + '.')
           for a in app.findall('provider')):
        raise ValueError('Unexpected provider authority')


if __name__ == '__main__':
    verify(sys.stdin.buffer.read())
