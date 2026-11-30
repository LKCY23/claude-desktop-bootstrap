import AppKit
import PDFKit
import CryptoKit
import Foundation
import Darwin

func output(_ value:[String:Any],_ status:Int32=0)->Never {
    let data=(try? JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])) ?? Data("{}".utf8)
    FileHandle.standardOutput.write(data);FileHandle.standardOutput.write(Data([10]));exit(status)
}
func fail(_ code:String)->Never {output(["status":"failed","code":code],1)}
func physical(_ path:String,allowNew:Bool=false)->Bool {
    guard path.hasPrefix("/"),!path.dropFirst().split(separator:"/",omittingEmptySubsequences:false).contains(where:{["",".",".."].contains(String($0))}) else{return false}
    let checked=allowNew ? URL(fileURLWithPath:path).deletingLastPathComponent().path:path
    guard let pointer=realpath(checked,nil) else{return false};defer{free(pointer)}
    return String(cString:pointer)==checked
}
func boundedRead(_ handle:FileHandle,_ maximum:Int)throws->Data {
    var data=Data()
    while let chunk=try handle.read(upToCount:min(65536,maximum+1-data.count)),!chunk.isEmpty {
        data.append(chunk);if data.count>maximum{throw CocoaError(.fileReadTooLarge)}
    }
    return data
}
// Exact native Read dependency seam. Code owns original-path permission checks.
func compatibility(_ name:String,_ args:[String])->Never {
    if args==["-v"] || args==["--version"] {print("Bootstrap PDFKit "+name+" 1.0.0");exit(0)}
    var first=1,last:Int?,scale=1200,format=NSBitmapImageRep.FileType.jpeg,positionals:[String]=[],index=0
    let valued=Set(["-f","-l","-r","-scale-to","-scale-to-x","-scale-to-y","-jpegopt"])
    while index<args.count {
        let value=args[index]
        if valued.contains(value) {
            guard index+1<args.count else{fail("pdf_arguments_invalid")};let next=args[index+1]
            if value=="-f" {guard let n=Int(next),n>0 else{fail("page_range_invalid")};first=n}
            else if value=="-l" {guard let n=Int(next),n>0 else{fail("page_range_invalid")};last=n}
            else if value.hasPrefix("-scale-to") {if let n=Int(next),n>0{scale=min(n,1800)}}
            index+=2;continue
        }
        if value=="-png"{format = .png}else if value=="-jpeg" || value=="-q" || value=="-singlefile" || value=="--" {}else if value=="-" || !value.hasPrefix("-"){positionals.append(value)}else{fail("pdf_arguments_unsupported")}
        index+=1
    }
    guard (name=="pdfinfo" && positionals.count==1) || (name=="pdftoppm" && positionals.count==2) else{fail("pdf_arguments_invalid")}
    let source=positionals[0],raw:Data
    if source=="-" {guard let value=try? boundedRead(FileHandle.standardInput,20*1024*1024),!value.isEmpty,value.count<=20*1024*1024 else{fail("source_size_or_type")};raw=value}
    else {guard source.hasPrefix("/"),physical(source) else{fail("physical_pdf_paths_required")};let fd=open(source,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);guard fd>=0 else{fail("source_unreadable")};var info=stat();guard fstat(fd,&info)==0,(info.st_mode&S_IFMT)==S_IFREG,info.st_size>0,info.st_size<=20*1024*1024 else{close(fd);fail("source_size_or_type")};let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true);guard let value=try? boundedRead(handle,20*1024*1024),value.count==info.st_size else{fail("source_changed")};raw=value}
    guard let doc=PDFDocument(data:raw),!doc.isLocked else{fputs("PDF is password-protected or invalid\n",stderr);exit(1)}
    if name=="pdfinfo" {print("Pages: \(doc.pageCount)\nEncrypted: no\nPDF version: 1.7");exit(0)}
    let end=last ?? doc.pageCount
    guard first>0,end>=first,end<=doc.pageCount,end-first<20 else{fputs("Wrong page range given; last page (\(doc.pageCount))\n",stderr);exit(1)}
    let prefix=URL(fileURLWithPath:positionals[1]);guard positionals[1].hasPrefix("/"),physical(prefix.path,allowNew:true),FileManager.default.fileExists(atPath:prefix.deletingLastPathComponent().path) else{fail("physical_output_required")}
    do {
        for number in first...end {
            guard let page=doc.page(at:number-1) else{fail("page_unavailable")};let rect=page.bounds(for:.mediaBox)
            guard rect.width.isFinite,rect.height.isFinite,rect.width>0,rect.height>0,rect.width<=20000,rect.height<=20000 else{fail("page_geometry_unsupported")}
            let image=page.thumbnail(of:NSSize(width:scale,height:scale),for:.mediaBox)
            guard let tiff=image.tiffRepresentation,let bitmap=NSBitmapImageRep(data:tiff),let data=bitmap.representation(using:format,properties:[.compressionFactor:0.85]) else{fail("render_failed")}
            let file=URL(fileURLWithPath:prefix.path+"-"+String(number)+(format == .png ? ".png":".jpg"));guard !FileManager.default.fileExists(atPath:file.path) else{fail("new_page_output_required")};try data.write(to:file,options:.withoutOverwriting);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        };exit(0)
    } catch {fail("page_output_failed")}
}
if CommandLine.arguments.count>=3 && CommandLine.arguments[1]=="--compat" {let name=CommandLine.arguments[2];guard ["pdfinfo","pdftoppm"].contains(name) else{fail("pdf_tool_unsupported")};compatibility(name,Array(CommandLine.arguments.dropFirst(3)))}
if CommandLine.arguments==[CommandLine.arguments[0],"--version"] {print("Bootstrap PDF 1.0.0");exit(0)}
let arguments=Array(CommandLine.arguments.dropFirst())
func option(_ name:String)->String {guard arguments.filter({$0==name}).count==1,let i=arguments.firstIndex(of:name),i+1<arguments.count else{fail("arguments_required")};return arguments[i+1]}
guard arguments.count==6 else{fail("arguments_invalid")}
let input=URL(fileURLWithPath:option("--input")),destination=URL(fileURLWithPath:option("--output")),pages=option("--pages")
guard option("--input").hasPrefix("/"),option("--output").hasPrefix("/"),physical(input.path),physical(destination.path,allowNew:true),input.pathExtension.lowercased()=="pdf" else{fail("physical_pdf_paths_required")}
guard pages.range(of:"^[1-9][0-9]*(?:-[1-9][0-9]*)?$",options:.regularExpression) != nil else{fail("page_range_invalid")}
let parts=pages.split(separator:"-",omittingEmptySubsequences:false)
guard (1...2).contains(parts.count),let first=Int(parts[0]),let last=Int(parts.last!),first>0,last>=first,last-first<20 else{fail("page_range_invalid")}
let fd=open(input.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK);guard fd>=0 else{fail("source_unreadable")}
var info=stat();guard fstat(fd,&info)==0,(info.st_mode&S_IFMT)==S_IFREG,info.st_size>0,info.st_size<=20*1024*1024 else{close(fd);fail("source_size_or_type")}
let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
guard let raw=try? boundedRead(handle,20*1024*1024),raw.count==info.st_size else{fail("source_changed")}
guard let document=PDFDocument(data:raw),!document.isLocked else{fail("pdf_invalid_or_locked")}
guard last<=document.pageCount else{fail("pages_out_of_range")}
let fm=FileManager.default;guard !fm.fileExists(atPath:destination.path),fm.fileExists(atPath:destination.deletingLastPathComponent().path) else{fail("new_output_directory_required")}
do {
    try fm.createDirectory(at:destination,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    var text="",images:[String]=[]
    for number in first...last {
        guard let page=document.page(at:number-1) else{fail("page_unavailable")}
        let rect=page.bounds(for:.mediaBox)
        guard rect.width.isFinite,rect.height.isFinite,rect.width>0,rect.height>0,rect.width<=20000,rect.height<=20000 else{fail("page_geometry_unsupported")}
        let pageText=page.string ?? "";guard pageText.utf8.count<=200000,text.utf8.count+pageText.utf8.count<=1024*1024 else{fail("pdf_text_limit")}
        let image=page.thumbnail(of:NSSize(width:1200,height:1200),for:.mediaBox)
        guard let tiff=image.tiffRepresentation,let bitmap=NSBitmapImageRep(data:tiff),let png=bitmap.representation(using:.png,properties:[:]) else{fail("render_failed")}
        let path=destination.appendingPathComponent("page-\(number).png");try png.write(to:path,options:.atomic);try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path);images.append(path.path)
        text+="\nPAGE \(number)\n"+pageText+"\nPAGE_IMAGE: "+path.path+"\n"
    }
    let file=destination.appendingPathComponent("readable.txt");try text.write(to:file,atomically:true,encoding:.utf8);try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
    output(["status":"passed","toolVersion":"1.0.0","renderer":"macOS PDFKit","sourceSha256":SHA256.hash(data:raw).map{String(format:"%02x",$0)}.joined(),"pageCount":document.pageCount,"pages":pages,"textFile":file.path,"images":images,"textPreview":String(text.prefix(2000)),"ocr":false])
} catch {fail("output_write_failed")}
