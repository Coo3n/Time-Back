import socket
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from shared.worker import UsageRuntime
class WorkerRecovery(unittest.TestCase):
 def test_retries_port_after_previous_worker_releases_it(self):
  with tempfile.TemporaryDirectory() as folder:
   busy=socket.socket();busy.bind(('127.0.0.1',0));busy.listen();port=busy.getsockname()[1]
   with patch('shared.worker.time.monotonic',return_value=0):runtime=UsageRuntime(Path(folder)/'rules.json',port)
   self.addCleanup(runtime.store.close);self.assertIsNone(runtime.proxy);busy.close()
   with patch('shared.worker.time.monotonic',return_value=10):result=runtime.tick({})
   if runtime.proxy:
    self.addCleanup(runtime.proxy.server_close);self.addCleanup(runtime.proxy.shutdown)
   self.assertTrue(result['proxyRunning'],'Proxy must recover from a transient occupied port')
   self.assertIsNone(result['error'])
