"""Current-user WinINet settings, backed up before modification."""
import json
from pathlib import Path
INSTALLED = dict(flags=3, server='http=127.0.0.1:8876;https=127.0.0.1:8876', bypass='<local>;localhost;127.0.0.1;[::1]', url='')
class ProxyManager:
    def __init__(self, adapter, backup): self.adapter, self.backup = adapter, Path(backup)
    def status(self):
        current=self.adapter.read(); ours=current==INSTALLED
        return dict(connected=ours,configured=ours,partial=False,conflict=not ours and bool(current['flags'] & 14),canDisconnect=self.backup.exists(),services=['Windows'] if ours else [])
    def enable(self):
        current=self.adapter.read()
        if current==INSTALLED:return
        if current['flags'] & 14:raise ValueError('Уже используется другой прокси или автоконфигурация. Time Back не заменяет настройки VPN.')
        if self.backup.exists() and current!=json.loads(self.backup.read_text())['original']:raise ValueError('Настройки изменились. Сначала проверь восстановление сети.')
        self.backup.parent.mkdir(parents=True,exist_ok=True);temporary=self.backup.with_suffix('.tmp')
        temporary.write_text(json.dumps(dict(original=current,installed=INSTALLED)),encoding='utf-8');temporary.replace(self.backup)
        self.adapter.write(INSTALLED)
        if self.adapter.read()!=INSTALLED:raise OSError('Windows не применила настройки. Резервная копия сохранена.')
    def disable(self):
        if not self.backup.exists():return
        saved=json.loads(self.backup.read_text(encoding='utf-8'));current=self.adapter.read()
        if current==saved['original']:self.backup.unlink();return
        if current!=saved['installed']:raise ValueError('Настройки изменены другим приложением. Они сохранены без изменений.')
        self.adapter.write(saved['original'])
        if self.adapter.read()!=saved['original']:raise OSError('Windows не восстановила настройки. Попробуй ещё раз.')
        self.backup.unlink()
class WinInetSettings:
    def __init__(self):
        import ctypes as C
        from ctypes import wintypes as W
        self.C,self.W=C,W
        class Value(C.Union):_fields_=[('number',W.DWORD),('text',C.c_void_p),('time',W.FILETIME)]
        class Option(C.Structure):_fields_=[('kind',W.DWORD),('value',Value)]
        class Options(C.Structure):_fields_=[('size',W.DWORD),('connection',W.LPWSTR),('count',W.DWORD),('error',W.DWORD),('options',C.POINTER(Option))]
        self.Option,self.Options=Option,Options
        self.api=C.WinDLL('wininet',use_last_error=True)
        self.api.InternetQueryOptionW.argtypes=[C.c_void_p,W.DWORD,C.c_void_p,C.POINTER(W.DWORD)];self.api.InternetQueryOptionW.restype=W.BOOL
        self.api.InternetSetOptionW.argtypes=[C.c_void_p,W.DWORD,C.c_void_p,W.DWORD];self.api.InternetSetOptionW.restype=W.BOOL
        self.kernel=C.WinDLL('kernel32',use_last_error=True);self.kernel.GlobalFree.argtypes=[C.c_void_p];self.kernel.GlobalFree.restype=C.c_void_p
    def options(self):
        options=(self.Option*4)()
        for i in range(4):options[i].kind=i+1
        return options,self.Options(self.C.sizeof(self.Options),None,4,0,options)
    def read(self):
        C,W=self.C,self.W;options,container=self.options();size=W.DWORD(C.sizeof(container))
        if not self.api.InternetQueryOptionW(None,75,C.byref(container),C.byref(size)):raise C.WinError(C.get_last_error())
        result=dict(flags=int(options[0].value.number))
        for i,name in enumerate(['server','bypass','url'],1):
            pointer=options[i].value.text
            try:result[name]=C.wstring_at(pointer) if pointer else ''
            finally:
                if pointer:self.kernel.GlobalFree(pointer)
        return result
    def write(self,value):
        C=self.C;options,container=self.options();options[0].value.number=value['flags']
        buffers=[C.create_unicode_buffer(value[name]) for name in ['server','bypass','url']]
        for i,buffer in enumerate(buffers,1):options[i].value.text=C.cast(buffer,C.c_void_p).value
        if not self.api.InternetSetOptionW(None,75,C.byref(container),C.sizeof(container)):raise C.WinError(C.get_last_error())
        self.api.InternetSetOptionW(None,39,None,0);self.api.InternetSetOptionW(None,37,None,0)
if __name__=='__main__':
    import os
    ProxyManager(WinInetSettings(),Path(os.environ['LOCALAPPDATA'])/'TimeBack/system-proxy-backup.json').disable()
    print('Прежние настройки сети восстановлены.')
