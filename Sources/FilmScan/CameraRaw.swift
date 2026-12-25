import Foundation

/// The recipe as settings for Lightroom and Camera Raw: one tone curve for each color.
///
/// This is only close to the picture in this app, because those programs convert the colors of the RAW file themselves and do not know
/// the film, the separation of colors or the crop.
public enum CameraRaw {
    /// Points of the curve of one channel from 0 to 255. Those programs apply them to levels that are encoded much like sRGB.
    static func points(_ model: FilmModel, channel: Int) -> [(x: Int, y: Int)] {
        // Closer together in the dark part, where the highlights of a negative are.
        let inputs = [0, 4, 8, 12, 16, 22, 28, 34, 42, 50, 60, 70, 82, 94, 108, 122, 138, 154, 172, 190, 210, 230, 255]
        return inputs.map { ($0, Int((model.curve(channel, light: FilmModel.decode(Double($0) / 255)) * 255).rounded())) }
    }

    /// Text of an XMP file. Rating and orientation are included, because the file next to a photo has room for only one program's settings.
    public static func sidecar(_ recipe: FilmRecipe, rating: Int = 0, orientation: UInt32? = nil) -> String {
        let model = FilmModel(recipe)
        func curve(_ name: String, _ channel: Int) -> String {
            let entries = points(model, channel: channel).map { "     <rdf:li>\($0.x), \($0.y)</rdf:li>" }.joined(separator: "\n")
            return "   <crs:\(name)>\n    <rdf:Seq>\n\(entries)\n    </rdf:Seq>\n   </crs:\(name)>"
        }
        let turned = orientation.map { "\n   tiff:Orientation=\"\($0)\"" } ?? ""
        return """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
           xmlns:xmp="http://ns.adobe.com/xap/1.0/"
           xmlns:tiff="http://ns.adobe.com/tiff/1.0/"
           xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
           xmp:CreatorTool="R5C Remote"
           xmp:Rating="\(rating)"\(turned)
           crs:Version="15.0"
           crs:ProcessVersion="11.0"
           crs:WhiteBalance="Custom"
           crs:Temperature="5500"
           crs:Tint="0"
           crs:Saturation="\(recipe.kind == .blackAndWhite ? -100 : Int(recipe.saturation.rounded()))"
           crs:ToneCurveName2012="Custom"
           crs:HasSettings="True">
        \(curve("ToneCurvePV2012Red", 0))
        \(curve("ToneCurvePV2012Green", 1))
        \(curve("ToneCurvePV2012Blue", 2))
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>

        """
    }
}
