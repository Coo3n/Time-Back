import tempfile
from pathlib import Path
import unittest
from windows.system_proxy import ProxyManager

class MemorySettings:
 def __init__(self, **value):self.value=value or dict(flags=1,server='',bypass='',url='');self.writes=0
 def read(self):return dict(self.value)
 def write(self,value):self.value=dict(value);self.writes+=1
class SystemProxyTests(unittest.TestCase):
 def setUp(self):
  self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup);self.path=Path(self.temp.name)/'backup.json'
 def test_enable_repeat_restore_exactly(self):
  adapter=MemorySettings();original=adapter.read();manager=ProxyManager(adapter,self.path)
  manager.enable();self.assertTrue(manager.status()['connected']);manager.enable();manager.disable()
  self.assertEqual(adapter.read(),original);self.assertFalse(self.path.exists())
 def test_foreign_proxy_or_pac_never_overwritten(self):
  for flags in [3,5,9]:
   adapter=MemorySettings(flags=flags,server='foreign:8080',bypass='private',url='https://config/pac')
   manager=ProxyManager(adapter,self.path)
   with self.assertRaises(ValueError):manager.enable()
   self.assertEqual(adapter.writes,0)
 def test_external_change_not_restored_over(self):
  adapter=MemorySettings();manager=ProxyManager(adapter,self.path);manager.enable();adapter.value['server']='vpn:8888';before=adapter.read()
  with self.assertRaises(ValueError):manager.disable()
  self.assertEqual(adapter.read(),before);self.assertTrue(self.path.exists())
 def test_backup_exists_before_os_mutation(self):
  adapter=MemorySettings();manager=ProxyManager(adapter,self.path)
  def fail(value):
   self.assertTrue(self.path.exists());raise OSError('OS denied')
  adapter.write=fail
  with self.assertRaises(OSError):manager.enable()
  self.assertTrue(self.path.exists())
