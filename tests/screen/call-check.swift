// Exit 1 and a reason while someone is in a call: an app records sound, or a floating window of Chrome, Zoom, Teams
// or FaceTime is on the screen. screen-when-idle.sh waits for exit 0.
import CoreAudio
import CoreGraphics
import Darwin

func u32(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> UInt32 {
    var a = AudioObjectPropertyAddress(
        mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var v: UInt32 = 0
    var n: UInt32 = 4
    AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v)
    return v
}
let root = AudioObjectID(kAudioObjectSystemObject)
var a = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain)
var n: UInt32 = 0
AudioObjectGetPropertyDataSize(root, &a, 0, nil, &n)
var ids = [AudioObjectID](repeating: 0, count: Int(n) / 4)
AudioObjectGetPropertyData(root, &a, 0, nil, &n, &ids)
for i in ids where u32(i, kAudioProcessPropertyIsRunningInput) == 1 {
    print("busy: process \(u32(i, kAudioProcessPropertyPID)) records sound")
    exit(1)
}
for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly], 0) as? [[String: Any]]) ?? [] {
    let o = (w["kCGWindowOwnerName"] as? String ?? "").lowercased()
    let l = w["kCGWindowLayer"] as? Int ?? 0
    let h = (w["kCGWindowBounds"] as? [String: CGFloat])?["Height"] ?? 0
    if (1...100).contains(l), h > 120, ["chrome", "zoom", "teams", "facetime"].contains(where: o.contains) {
        print("busy: a small window of \(o)")
        exit(1)
    }
}
