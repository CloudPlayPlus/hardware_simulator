import Cocoa
import CommonCrypto

final class CursorHasher {
    private struct CursorSignature: Hashable {
        let imageHash: String
        let hotSpotX: Double
        let hotSpotY: Double
    }

    private var cursorIds: [CursorSignature: Int] = [:]

    init() {
        calculateHashesForDefaultCursors()
    }

    private func calculateHashesForDefaultCursors() {
        let defaultCursors: [NSCursor : Int] = [
         .arrow : 32512,                // IDC_ARROW
         .iBeam : 32513,                // IDC_IBEAM
         .crosshair : 32515,             // IDC_CROSS
         .pointingHand:32649,           // IDC_HAND
         .resizeLeftRight:32644,        // IDC_SIZEWE
         .resizeUpDown:32645,           // IDC_SIZENS
         .operationNotAllowed:32648,    // IDC_NO
         .closedHand: 32401,          // custom grabbing
         .openHand: 32402,            // custom grab
         .resizeUp:32403,             // custom resizeUp
         .resizeDown:32404,           // custom resizeDown
         .resizeLeft:32405,           // custom resizeLeft
         .resizeRight:32406,          // custom resizeRight
         .disappearingItem:32407,     // custom disappearing
         .contextualMenu:32408,       // custom contextMenu
         .dragLink:  32409,           // custom alias
         .dragCopy:  32410,          // custom copy
         .iBeamCursorForVerticalLayout : 32411 // custom verticalText
      ]

      for (cursor,index) in defaultCursors {
          cursorIds[signature(for: cursor)] = index

          // 打印每个光标的尺寸
          if let rep = cursor.image.representations.first as? NSBitmapImageRep {
              print("Cursor \(index) size: \(rep.pixelsWide)x\(rep.pixelsHigh)")
          }
      }
    }

    private func signature(for cursor: NSCursor) -> CursorSignature {
        CursorSignature(
          imageHash: sha256ForAllBitmapReps(in: cursor.image),
          hotSpotX: Double(cursor.hotSpot.x),
          hotSpotY: Double(cursor.hotSpot.y)
        )
    }

    func systemCursorId(for cursor: NSCursor) -> Int? {
        return cursorIds[signature(for: cursor)]
    }
}

func sha256ForAllBitmapReps(in image: NSImage) -> String {
    var alldata = Data()
    for rep in image.representations {
        if let bitmapRep = rep as? NSBitmapImageRep {
            guard let pixelData = bitmapRep.bitmapData else { continue }
            let dataSize = bitmapRep.bytesPerRow * bitmapRep.pixelsHigh
            let data = Data(bytes: pixelData, count: dataSize)
            alldata.append(data)
        }
    }

    var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    alldata.withUnsafeBytes {
        _ = CC_SHA256($0.baseAddress, CC_LONG(alldata.count), &hash)
    }

    let hashString = hash.map { String(format: "%02x", $0) }.joined()
    return hashString
}
