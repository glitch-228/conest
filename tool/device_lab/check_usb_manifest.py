"""Validate the final probe APK's merged manifest before CI publishes it."""
import sys
import xml.etree.ElementTree as ET


def check(document):
    root = ET.fromstring(document)
    android = '{http://schemas.android.com/apk/res/android}'
    name = android + 'name'

    def require(ok):
        if not ok:
            raise ValueError('Expected an isolated launcher and INTERNET only')

    require(root.tag == 'manifest')
    require(root.get('package') == 'dev.conest.conest.debug.usbprobe')
    require(android + 'sharedUserId' not in root.attrib)
    require(all(e.tag in ('application', 'uses-sdk', 'uses-permission') for e in root))
    permission, = root.findall('uses-permission')
    require(permission.get(name) == 'android.permission.INTERNET')
    app, = root.findall('application')
    require(app.get(name) in (None, 'android.app.Application'))
    require(app.get(android + 'allowBackup') == 'false')
    require(app.get(android + 'debuggable') == 'true')
    require(all(e.tag in ('activity', 'meta-data') for e in app))
    require(sorted((e.get(name), e.get(android + 'value')) for e in app.findall('meta-data')) == [
        ('flutterEmbedding', '2'),
        ('flutter_deeplinking_enabled', 'false'),
    ])
    activity, = app.findall('activity')
    require([e.tag for e in activity] == ['intent-filter'])
    require(activity.get(name) == 'dev.conest.conest.UsbProbeActivity')
    require(activity.get(android + 'exported') == 'true')
    intent, = activity.findall('intent-filter')
    require(sorted((e.tag, e.get(name)) for e in intent) == [
        ('action', 'android.intent.action.MAIN'),
        ('category', 'android.intent.category.LAUNCHER'),
    ])


if __name__ == '__main__':
    check(sys.stdin.buffer.read())
