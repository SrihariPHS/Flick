import AppKit
import CryptoKit
import PDFKit
import Security
import UniformTypeIdentifiers
import Vision

// Small native jobs for Flick's own tools: reading documents, forms, making PDFs, the Trash and private notes.
// One JSON object arrives on standard input and one leaves on standard output. It never replaces a file.

struct Problem:Error {let text:String;init(_ text:String){self.text=text}}
typealias Object=[String:Any]

func url(_ path:Any?) throws->URL {
    guard let path=path as? String,path.hasPrefix("/") else{throw Problem("No file was given.")}
    return URL(fileURLWithPath:path)
}
func fresh(_ path:Any?) throws->URL {
    let to=try url(path)
    guard !FileManager.default.fileExists(atPath:to.path) else{throw Problem("There is already a file called “\(to.lastPathComponent)”.")}
    return to
}
func pdf(_ from:URL) throws->PDFDocument {
    guard let doc=PDFDocument(url:from) else{throw Problem("“\(from.lastPathComponent)” can’t be opened as a PDF. It may be damaged.")}
    if doc.isLocked {throw Problem("“\(from.lastPathComponent)” needs a password. Open it yourself first and save a copy without one.")}
    return doc
}

// MARK: Reading

func lines(_ image:CGImage) throws->[(text:String,box:CGRect)] {
    let ask=VNRecognizeTextRequest();ask.recognitionLevel = .accurate;ask.usesLanguageCorrection=true;ask.automaticallyDetectsLanguage=true
    try VNImageRequestHandler(cgImage:image).perform([ask])
    return (ask.results ?? []).compactMap{r in r.topCandidates(1).first.map{($0.string,r.boundingBox)}}
        .sorted{a,b in abs(a.box.midY-b.box.midY)>0.008 ? a.box.midY>b.box.midY:a.box.minX<b.box.minX}
}
/// Words on the same height read as one line, so a form's label stays with its answer.
func written(_ found:[(text:String,box:CGRect)])->String {
    var out=[[(text:String,box:CGRect)]]()
    for one in found {
        if let last=out.last?.last,abs(last.box.midY-one.box.midY)<=0.008 {out[out.count-1].append(one)} else {out.append([one])}
    }
    return out.map{$0.map(\.text).joined(separator:"   ")}.joined(separator:"\n")
}
func picture(_ page:PDFPage,width:CGFloat=1700)->CGImage? {
    let box=page.bounds(for:.cropBox),turned=page.rotation%180 != 0,w=turned ? box.height:box.width,h=turned ? box.width:box.height
    let scale=width/max(1,w)
    guard w>0,h>0,let c=CGContext(data:nil,width:Int(width),height:Int(h*scale),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else{return nil}
    c.setFillColor(.white);c.fill(CGRect(x:0,y:0,width:width,height:h*scale));c.scaleBy(x:scale,y:scale)
    page.draw(with:.cropBox,to:c);return c.makeImage()
}
func image(_ from:URL)->CGImage? {
    guard let source=CGImageSourceCreateWithURL(from as CFURL,nil) else{return nil}
    // Upright, and no larger than reading needs.
    return CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:2600] as CFDictionary)
}
func rich(_ from:URL) throws->NSAttributedString {
    var kind:NSAttributedString.DocumentType?
    switch from.pathExtension.lowercased() {
    case "docx":kind = .officeOpenXML
    case "doc":kind = .docFormat
    case "rtf":kind = .rtf
    case "rtfd":kind = .rtfd
    case "odt":kind = .openDocument
    default:break
    }
    if kind==nil {
        var used=String.Encoding.utf8
        let text=try (try? String(contentsOf:from,encoding:.utf8)) ?? String(contentsOf:from,usedEncoding:&used)
        return NSAttributedString(string:text,attributes:[.font:NSFont.systemFont(ofSize:11.5)])
    }
    return try NSAttributedString(url:from,options:[.documentType:kind!],documentAttributes:nil)
}
func read(_ from:URL,pages:Int,scan:Bool) throws->Object {
    let type=UTType(filenameExtension:from.pathExtension)
    if type?.conforms(to:.pdf)==true {
        let doc=try pdf(from);var text=[String](),scanned=0
        for i in 0..<min(pages,doc.pageCount) {
            guard let page=doc.page(at:i) else{continue}
            var words=page.string ?? ""
            if words.trimmingCharacters(in:.whitespacesAndNewlines).count<12,scan,let shot=picture(page) {words=written(try lines(shot));scanned+=1}
            let added=page.annotations.filter{$0.type=="FreeText"}.compactMap(\.contents).filter{!$0.isEmpty}
            if !added.isEmpty {words+="\nWritten on it: "+added.joined(separator:" | ")}
            text.append(doc.pageCount>1 ? "[page \(i+1)]\n"+words:words)
        }
        return ["text":text.joined(separator:"\n"),"pages":doc.pageCount,"scanned":scanned,"fields":fields(doc)]
    }
    if type?.conforms(to:.image)==true {
        guard scan else{return ["text":"","pages":1,"scanned":0]}
        guard let shot=image(from) else{throw Problem("“\(from.lastPathComponent)” can’t be opened as a picture.")}
        return ["text":written(try lines(shot)),"pages":1,"scanned":1]
    }
    return ["text":try rich(from).string,"pages":1,"scanned":0]
}

// MARK: Forms

/// The words printed closest to a box: to its left on the same line, otherwise just above it. A tick box reads from its right.
func label(_ field:PDFAnnotation,_ page:PDFPage)->String {
    let b=field.bounds,tick=field.widgetFieldType == .button
    func words(_ r:CGRect)->String {(page.selection(for:r)?.string ?? "").components(separatedBy:.whitespacesAndNewlines).filter{!$0.isEmpty}.joined(separator:" ")}
    let right=words(CGRect(x:b.maxX+1,y:b.minY-1,width:260,height:b.height+2)),left=words(CGRect(x:max(0,b.minX-230),y:b.minY,width:min(229,b.minX),height:max(8,b.height-2)))
    let above=words(CGRect(x:b.minX-2,y:b.maxY+1,width:max(b.width,140),height:13))
    let best=tick ? [right,left,above]:[left,above,right]
    return String((best.first{!$0.isEmpty} ?? "").suffix(120))
}
func fields(_ doc:PDFDocument)->[Object] {
    var out=[Object]();var seen=[String:Int]()
    for p in 0..<doc.pageCount {
        guard let page=doc.page(at:p) else{continue}
        for a in page.annotations where a.type=="Widget" {
            let name=a.fieldName ?? "field \(out.count+1)"
            var kind="text",value=a.widgetStringValue ?? "",options=[String]()
            switch a.widgetFieldType {
            case .button:
                if a.widgetControlType == .pushButtonControl {continue}
                kind=a.widgetControlType == .radioButtonControl ? "choice":"tick";value=a.buttonWidgetState == .onState ? "yes":"no"
                if kind=="choice" {
                    let option=a.buttonWidgetStateString
                    if let i=seen[name] {
                        out[i]["options"]=(out[i]["options"] as? [String] ?? [])+[option]
                        if a.buttonWidgetState == .onState {out[i]["value"]=option}
                        continue
                    }
                    options=[option];value=a.buttonWidgetState == .onState ? option:""
                }
            case .choice:kind="list";options=a.choices ?? []
            case .signature:kind="signature"
            default:if a.isMultiline {kind="long text"}
            }
            if seen[name] != nil {continue}
            seen[name]=out.count
            var row:Object=["name":name,"label":label(a,page),"kind":kind,"value":value,"page":p+1]
            if !options.isEmpty {row["options"]=options}
            if a.maximumLength>0 {row["limit"]=a.maximumLength}
            if a.isReadOnly {row["locked"]=true}
            out.append(row)
        }
    }
    return out
}
/// Put answers into a form's own fields.
func fill(_ q:Object) throws->Object {
    let doc=try pdf(url(q["path"])),to=try fresh(q["to"])
    let answers=q["values"] as? [String:String] ?? [:]
    var left=Set(answers.keys)
    for p in 0..<doc.pageCount {
        for a in doc.page(at:p)?.annotations ?? [] where a.type=="Widget" {
            guard let name=a.fieldName,let value=answers[name],!a.isReadOnly,a.widgetFieldType != .signature else{continue}
            if a.widgetFieldType == .button {
                let on=a.widgetControlType == .radioButtonControl ? a.buttonWidgetStateString.caseInsensitiveCompare(value) == .orderedSame:["yes","true","1","on","x"].contains(value.lowercased())
                a.buttonWidgetState=on ? .onState:.offState
            } else {a.widgetStringValue=value}
            left.remove(name)
        }
    }
    // Words written straight onto a page that has no fields.
    for mark in q["marks"] as? [Object] ?? [] {
        guard let n=mark["page"] as? Int,let page=doc.page(at:n-1),let x=mark["x"] as? Double,let y=mark["y"] as? Double,let text=mark["text"] as? String else{continue}
        let size=mark["size"] as? Double ?? 11,font=NSFont(name:"Helvetica",size:size) ?? .systemFont(ofSize:size)
        let wide=(text as NSString).size(withAttributes:[.font:font])
        let a=PDFAnnotation(bounds:CGRect(x:x,y:y-size*0.3,width:wide.width+8,height:size*1.5),forType:.freeText,withProperties:nil)
        a.font=font;a.fontColor=NSColor(srgbRed:0.05,green:0.1,blue:0.4,alpha:1);a.color = .clear;a.contents=text
        let edge=PDFBorder();edge.lineWidth=0;a.border=edge;page.addAnnotation(a)
    }
    guard doc.write(to:to) else{throw Problem("The filled copy couldn’t be saved.")}
    // Read back from the disk, never from memory.
    return ["fields":fields(try pdf(to)),"unknown":Array(left)]
}
/// Where to write beside a printed label on a page without fields.
func spots(_ q:Object) throws->Object {
    let doc=try pdf(url(q["path"]));var out=Object()
    for label in q["labels"] as? [String] ?? [] {
        var found=[Object]()
        for hit in doc.findString(label,withOptions:.caseInsensitive) {
            guard let page=hit.pages.first else{continue}
            let b=hit.bounds(for:page),frame=page.bounds(for:.cropBox)
            let line=page.selection(for:CGRect(x:b.maxX+0.5,y:b.minY,width:frame.maxX-b.maxX,height:max(6,b.height)))
            let after=line?.string ?? "",trimmed=after.trimmingCharacters(in:CharacterSet(charactersIn:" :\t\n"))
            // Only onto a blank: nothing after the label, or a ruled gap made of dots or lines.
            let gap=trimmed.prefix{"_.…·-".contains($0)}.count
            guard trimmed.isEmpty || gap>=3 else{continue}
            var x=b.maxX+6
            if gap>=3,let line {
                for one in line.selectionsByLine() {
                    let part=one.bounds(for:page);if part.minX>b.maxX-1 {x=max(x,part.minX+3);break}
                }
            }
            found.append(["page":doc.index(for:page)+1,"x":x,"y":b.minY+b.height*0.28,"size":min(14,max(9,b.height*0.98)),"room":frame.maxX-x-18])
        }
        out[label]=found
    }
    return ["spots":out]
}

// MARK: Making PDFs

func pages(_ text:NSAttributedString)->PDFDocument {
    let paper=NSPrintInfo.shared.paperSize.width>100 ? NSPrintInfo.shared.paperSize:CGSize(width:595,height:842),edge:CGFloat=56
    let store=NSTextStorage(attributedString:text),layout=NSLayoutManager(),data=NSMutableData();store.addLayoutManager(layout)
    var box=CGRect(origin:.zero,size:paper)
    let c=CGContext(consumer:CGDataConsumer(data:data)!,mediaBox:&box,nil)!
    var done=0
    repeat {
        let holder=NSTextContainer(size:CGSize(width:paper.width-edge*2,height:paper.height-edge*2));holder.lineFragmentPadding=0
        layout.addTextContainer(holder);let range=layout.glyphRange(for:holder)
        c.beginPDFPage(nil);c.translateBy(x:0,y:paper.height);c.scaleBy(x:1,y:-1)
        let old=NSGraphicsContext.current;NSGraphicsContext.current=NSGraphicsContext(cgContext:c,flipped:true)
        layout.drawBackground(forGlyphRange:range,at:CGPoint(x:edge,y:edge));layout.drawGlyphs(forGlyphRange:range,at:CGPoint(x:edge,y:edge))
        NSGraphicsContext.current=old;c.endPDFPage()
        if range.length==0 {break}
        done=NSMaxRange(range)
    } while done<layout.numberOfGlyphs
    c.closePDF();return PDFDocument(data:data as Data) ?? PDFDocument()
}
func document(_ from:URL) throws->PDFDocument {
    let type=UTType(filenameExtension:from.pathExtension)
    if type?.conforms(to:.pdf)==true {return try pdf(from)}
    if type?.conforms(to:.image)==true {
        guard let shot=image(from) else{throw Problem("“\(from.lastPathComponent)” can’t be opened as a picture.")}
        // On a sheet of paper, the way round the picture is.
        let wide=shot.width>shot.height,paper=wide ? CGSize(width:842,height:595):CGSize(width:595,height:842),data=NSMutableData();var box=CGRect(origin:.zero,size:paper)
        let scale=min((paper.width-36)/CGFloat(shot.width),(paper.height-36)/CGFloat(shot.height)),w=CGFloat(shot.width)*scale,h=CGFloat(shot.height)*scale
        let c=CGContext(consumer:CGDataConsumer(data:data)!,mediaBox:&box,nil)!
        c.beginPDFPage(nil);c.interpolationQuality = .high;c.draw(shot,in:CGRect(x:(paper.width-w)/2,y:(paper.height-h)/2,width:w,height:h));c.endPDFPage();c.closePDF()
        return PDFDocument(data:data as Data) ?? PDFDocument()
    }
    guard ["docx","doc","rtf","rtfd","odt","txt","md","csv"].contains(from.pathExtension.lowercased()) else{throw Problem("“\(from.lastPathComponent)” can’t be turned into a PDF here. Open it in its app and export it.")}
    return pages(try rich(from))
}
func join(_ q:Object) throws->Object {
    let to=try fresh(q["to"]),out=PDFDocument();var counts=[Int]()
    for path in q["paths"] as? [String] ?? [] {
        let doc=try document(url(path));counts.append(doc.pageCount)
        for i in 0..<doc.pageCount {if let page=doc.page(at:i)?.copy() as? PDFPage {out.insert(page,at:out.pageCount)}}
    }
    if let keep=q["keep"] as? [Int] {
        for i in stride(from:out.pageCount-1,through:0,by:-1) where !keep.contains(i+1) {out.removePage(at:i)}
    }
    guard out.pageCount>0,out.write(to:to),let check=PDFDocument(url:to),check.pageCount==out.pageCount else{throw Problem("The PDF couldn’t be made.")}
    return ["pages":check.pageCount,"counts":counts]
}

// MARK: Private notes

/// Paints over every line of a picture that holds one of the patterns, so the picture can be shown to someone else.
func veil(_ q:Object) throws->Object {
    guard let source=CGImageSourceCreateWithURL(URL(fileURLWithPath:q["path"] as? String ?? "") as CFURL,nil),let image=CGImageSourceCreateImageAtIndex(source,0,nil) else{throw Problem("That picture can’t be opened.")}
    let shapes=try (q["patterns"] as? [String] ?? []).map{try NSRegularExpression(pattern:$0,options:.caseInsensitive)}
    let found=try lines(image)
    func hit(_ s:String)->Bool {shapes.contains{$0.firstMatch(in:s,range:NSRange(s.startIndex...,in:s)) != nil}}
    var boxes=[CGRect]()
    for (i,one) in found.enumerated() {
        if hit(one.text) {boxes.append(one.box);continue}
        // One value can run over two boxes side by side, or on to the next line.
        for j in (i+1)..<max(i+1,min(found.count,i+4)) where !hit(found[j].text) && hit(one.text+" "+found[j].text) {boxes+=[one.box,found[j].box]}
    }
    guard !boxes.isEmpty else{return ["hidden":0]}
    let w=image.width,h=image.height
    guard let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else{throw Problem("That picture can’t be changed.")}
    c.draw(image,in:CGRect(x:0,y:0,width:w,height:h));c.setFillColor(CGColor(gray:0,alpha:1))
    for b in boxes {c.fill(CGRect(x:b.minX*CGFloat(w),y:b.minY*CGFloat(h),width:b.width*CGFloat(w),height:b.height*CGFloat(h)).insetBy(dx:-4,dy:-3))}
    guard let out=c.makeImage(),let to=CGImageDestinationCreateWithURL(URL(fileURLWithPath:q["to"] as? String ?? "") as CFURL,"public.png" as CFString,1,nil) else{throw Problem("That picture can’t be saved.")}
    CGImageDestinationAddImage(to,out,nil);guard CGImageDestinationFinalize(to) else{throw Problem("That picture can’t be saved.")}
    return ["hidden":boxes.count]
}

/// One key for this Mac, kept in the login keychain and never sent anywhere.
func key() throws->SymmetricKey {
    let find:[CFString:Any]=[kSecClass:kSecClassGenericPassword,kSecAttrService:"Flick private notes",kSecAttrAccount:"key"]
    var found:CFTypeRef?
    let status=SecItemCopyMatching(find.merging([kSecReturnData:true]){$1} as CFDictionary,&found)
    if status==errSecSuccess,let data=found as? Data {return SymmetricKey(data:data)}
    guard status==errSecItemNotFound else{throw Problem("The keychain is locked.")}
    let made=SymmetricKey(size:.bits256)
    let add=find.merging([kSecValueData:made.withUnsafeBytes{Data($0)},kSecAttrAccessible:kSecAttrAccessibleWhenUnlockedThisDeviceOnly,kSecAttrLabel:"Flick private notes"]){$1}
    guard SecItemAdd(add as CFDictionary,nil)==errSecSuccess else{throw Problem("The keychain wouldn’t keep Flick’s key.")}
    return made
}

func run(_ job:String,_ q:Object) throws->Object {
    switch job {
    case "read":
        let limit=q["pages"] as? Int ?? 40,scan=q["scan"] as? Bool ?? true,paths=q["paths"] as? [String] ?? []
        var out=[Object](repeating:[:],count:paths.count);let lock=NSLock()
        DispatchQueue.concurrentPerform(iterations:paths.count){i in
            let one:Object=autoreleasepool{
                do {return try read(URL(fileURLWithPath:paths[i]),pages:limit,scan:scan)}
                catch let e as Problem {return ["error":e.text]} catch {return ["error":error.localizedDescription]}
            }
            lock.lock();out[i]=one;lock.unlock()
        }
        return ["files":out]
    case "fill":return try fill(q)
    case "spots":return try spots(q)
    case "join":return try join(q)
    case "trash":
        var out=[String]()
        for path in q["paths"] as? [String] ?? [] {
            var went:NSURL?
            do {try FileManager.default.trashItem(at:URL(fileURLWithPath:path),resultingItemURL:&went);out.append((went as URL?)?.path ?? "")} catch {out.append("")}
        }
        return ["now":out]
    case "veil":return try veil(q)
    case "seal":return ["sealed":try AES.GCM.seal(Data((q["text"] as? String ?? "").utf8),using:key()).combined!.base64EncodedString()]
    case "open":
        guard let data=Data(base64Encoded:q["sealed"] as? String ?? ""),let box=try? AES.GCM.SealedBox(combined:data),let text=try? AES.GCM.open(box,using:key()) else{throw Problem("These notes were made on another Mac and can’t be opened here.")}
        return ["text":String(decoding:text,as:UTF8.self)]
    default:throw Problem("Unknown job.")
    }
}

@main struct Hands {
    static func main(){
        var out:Object,code:Int32=0
        do {
            let input=FileHandle.standardInput.readDataToEndOfFile()
            out=try run(CommandLine.arguments.dropFirst().first ?? "",(try? JSONSerialization.jsonObject(with:input) as? Object) ?? [:])
        } catch let e as Problem {out=["error":e.text];code=1} catch {out=["error":error.localizedDescription];code=1}
        FileHandle.standardOutput.write((try? JSONSerialization.data(withJSONObject:out)) ?? Data("{}".utf8));exit(code)
    }
}
