import Foundation
import Darwin

enum NetworkControl {
    static func enabled(path:String,uid:uid_t)->Bool {
        let fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
        guard fd>=0 else{return false};defer{close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_uid==uid,(info.st_mode&S_IFMT)==S_IFREG,info.st_size>0,info.st_size<1024 else{return false}
        var bytes=[UInt8](repeating:0,count:Int(info.st_size))
        guard Darwin.read(fd,&bytes,bytes.count)==bytes.count else{return false}
        let value=(try? JSONSerialization.jsonObject(with:Data(bytes))) as? [String:Any]
        return value?["enabled"] as? Bool == true
    }
    static func restored(_ status:[String:Any],since:Double)->Bool {
        guard status["running"] as? Bool == true,let updated=status["updated"] as? Double,updated>=since else{return false}
        return status["enabled"] as? Bool == false && status["owned"] as? Int == 0
    }
}
