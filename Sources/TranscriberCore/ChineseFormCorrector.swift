import Foundation

/// 第一層中文校正：修正「讀音對、字形錯」的字，例如「隻是」「後麵」「迴到」「係統」「註意」。
///
/// Mac 內建語音辨識（快速模式、即時字幕）輸出繁體時，常把簡體一對多的字轉錯形：
/// 簡體「只」對應繁體「只／隻」、「面」對應「面／麵」，辨識器挑錯了就成了「隻是」「上麵」。
/// 精準模式經過 ICU 簡轉繁，也會把本來就對的「了解」「干擾」轉成「瞭解」「乾擾」。
///
/// 做法是確定性的規則，不用 AI：遇到這類字，把每個寫法放回原位，看能和前後字組成字庫裡的哪個詞，
/// 能組成分數較高的詞的寫法勝出。組不成任何詞的字不動（「一碗麵」的「麵」單獨成詞，維持原樣）。
public enum ChineseFormCorrector {
    /// 同一組裡的字在簡體是同一個字。由 ICU「Hant-Hans」把字庫裡每個單字轉成簡體、同一個簡體字的歸成一組產生，
    /// 只留字庫裡有收的字。寫死在這裡，不在執行時產生，避免系統 ICU 版本不同時結果跟著變。
    static let groupList = """
        丑醜 個箇 丫枒 丰豐 為爲 么麼 了瞭 于於 云雲 亘亙 交跤 產産 亮喨 仆僕 侖崙 仿倣 眾衆 伙夥 偽僞 余餘 佛彿 佝痀 \
        佣傭 侄姪 借藉 克剋尅 関關 俱具 冢塚 冬鼕 冱沍 沖衝 凈淨 悽淒 准準 几幾 鳧鳬 兇凶 出齣 划劃 別彆 刮颳 制製 剃鬀 \
        剩賸 勛勳 勖勗 勤懃 升昇陞 卜蔔 滷鹵 卷捲 厄阨 曆歷 厠廁 厘釐 叁叄 發髮 只隻 嘆歎 吁籲 吃喫 吊弔 后後 \
        向嚮曏 吢吣唚 啓啟 呆獃 咬齩 咸鹹 咽嚥 哄閧鬨 嘩譁 唇脣 咷啕 嚙囓齧 喂餵 噪譟 回廻迴 團糰 困睏 坂阪 壇壜罈罎 \
        塤壎 垵埯 堤隄 墻牆 復複 夸誇 奬獎 奸姦 妝粧 媯嬀 姜薑 娘孃 宴醼 傢家 嘗嚐 尸屍 侷局跼 岙嶴 岩巖 帘簾 席蓆 \
        乾干幹 並併 倖幸 庄莊 床牀 彌瀰 弦絃 噹當 錄録 彝彞 彩綵 彷徬 征徵 御禦 德悳 志誌 憂懮 恆恒 卹恤 愨慤 愈癒 \
        慼戚 僇戮 扇搧 才纔 扎紮 托託 扣釦 折摺 拓搨 掛罣 挽輓 捂摀 捆綑 搗擣 捶搥 捻撚 撢撣 斂歛 斗闘鬥鬭 崑昆 昵暱 \
        晒曬 暗闇 曲麯 朴樸 杆桿 傑杰 松鬆 板闆 搆構 果菓 槍鎗 栖棲 慄栗 核覈 梁樑 櫺欞 棱稜 楫檝 搾榨 槖橐 檐簷 慾欲 \
        欵款 慇殷 毀燬 匯彙 沄澐 沈瀋 溈潙 沾霑 泄洩 氾汎泛 注註 浚濬 塗涂 温溫 游遊 溼濕 漓灕 漤灠 灶竈 炮砲礮 煉鍊 \
        焊銲 焰燄 熏燻 狸貍 玩翫 毬球 琅瑯 瓮甕 症癥 痴癡 瘺瘻 皁皂 眞真 眯瞇 睪睾 研硏 燐磷 礡礴 祢禰 囍禧 俬私 \
        竪豎 牋箋 筘簆 簽籤 箎篪 粗麤 糊餬 糟蹧 係系繫 累纍 縴纖 紖靷 綫線 絝袴 絕絶 綉繡 絛縧 綳繃 綠緑 繮韁 羣群 翱翺 \
        燿耀 肴餚 胡衚鬍 臟髒 腌醃 羶膻 緻致 輿轝 捨舍 艷豔 芸蕓 苧薴 範范 盪蕩 葯藥 獲穫 懞蒙 蔂虆 蔑衊 薯藷 籐藤 \
        虱蝨 蜷踡 蠧蠹 表錶 嫋嬝裊 証證 說説 諡謚 謭譾 榖穀谷 荳豆 贓贜 賫齎 贋贗 讚贊 辟闢 跡蹟 踰逾 遁遯 郁鬱 痠酸 \
        埰採采 裏裡里 鑑鑒 鍾鐘 鈎鉤 箝鉗 缽鉢 剷鏟 舖鋪 銹鏽 銳鋭 錘鎚 鎸鐫 閑閒 閱閲 僱雇 霉黴 面麵 韭韮 須鬚 頹頽 \
        顏顔 飢饑 餽饋 罵駡 鰐鱷 鰲鼇 鱉鼈 雞鷄 蔴麻 鞀鼗 鉨鑈 蒍蔿 \
        帳賬 千韆
        """
    // 最後兩組不是 ICU 產生的，是實測快速模式也常輸出的錯字形（「賬號」「三韆」）。
    // 上面刻意拿掉兩種寫法在台灣都通用的組（台臺檯颱、周週、布佈、盡儘、姐姊、念唸、煙菸、秘祕、污汙、杯盃、搜蒐、占佔），
    // 辨識器用哪個就保留哪個，不因字庫偏好其中一種就改動。

    static let groups: [Character: [Character]] = {
        var result: [Character: [Character]] = [:]
        for group in groupList.split(whereSeparator: \.isWhitespace) {
            let characters = Array(group)
            for character in characters { result[character] = characters }
        }
        return result
    }()

    /// 換掉的寫法要和前後字組成幾個字以內的詞。2～4 字已涵蓋三字詞與成語。
    static let maximumWordLength = 4
    /// 新寫法組成的詞和原本的詞不在同一段時（例如原字和左邊組詞、新字和右邊組詞），分數要多贏這麼多才換。
    /// 例：「升」和左字組成常用詞時，換成「昇」只能和右字組出分數略高（0.33）的詞，換了就錯；
    /// 「這隻能用」的「隻」換成「只」組成「只能」，比「這隻」高 1.06，該換。
    static let crossWindowMargin = 0.5
    /// 原字和新字在同一段都組得成詞時（不準／不准、局限／侷限），兩個詞都可能是對的，新詞要多贏這麼多才換。
    /// 例：「瞭解」換成「了解」贏 0.49，該換；「預估不準」的「不準」換成「不准」只贏 0.34，意思不同，不該換。
    static let sameWindowMargin = 0.4
    /// 不往這個方向改。「了」是極常用的助詞，換成「瞭」幾乎都錯（「聰明了」不是「聰明瞭」）；
    /// 「里」在台灣只用於「鄰里」「公里」，字庫卻有「市里」這類詞，「裡」「裏」不改成它。
    static let rejectedReplacements: Set<String> = ["了瞭", "裏里", "裡里"]
    /// 一次修正可能讓相鄰的字也能組詞（「裏麵」先修「麵」，「裏面」才看得出要改「裡面」），所以重跑幾輪。
    static let maximumPasses = 3

    public struct Change: Equatable, Sendable {
        public let offset: Int
        public let original: Character
        public let replacement: Character
    }

    public static func correct(_ text: String, lexicon: ChineseLexicon? = ChineseLexicon.shared) -> String {
        corrections(in: text, lexicon: lexicon).text
    }

    /// 回傳修正後的文字與每一處改動（位置以字元計）。字數不會改變。
    public static func corrections(
        in text: String, lexicon: ChineseLexicon? = ChineseLexicon.shared
    ) -> (text: String, changes: [Change]) {
        guard let lexicon, text.contains(where: { groups[$0] != nil }) else { return (text, []) }
        var characters = Array(text)
        let originals = characters
        for _ in 0..<maximumPasses {
            var changed = false
            for index in characters.indices {
                guard let variants = groups[characters[index]],
                      let replacement = bestVariant(at: index, in: characters, variants: variants, lexicon: lexicon)
                else { continue }
                characters[index] = replacement
                changed = true
            }
            if !changed { break }
        }
        let changes = characters.indices.compactMap { index in
            characters[index] == originals[index]
                ? nil
                : Change(offset: index, original: originals[index], replacement: characters[index])
        }
        return (String(characters), changes)
    }

    private struct Match {
        let range: Range<Int>
        let score: Double
    }

    /// 把 index 位置換成 character 之後，能組成的分數最高的詞。
    private static func bestWord(
        at index: Int, as character: Character, in characters: [Character], lexicon: ChineseLexicon,
        within range: Range<Int>? = nil
    ) -> Match? {
        var best: Match?
        let lengths = range.map { [$0.count] } ?? Array(2...maximumWordLength)
        for length in lengths {
            let starts = range.map { [$0.lowerBound] } ?? Array((index - length + 1)...index)
            for start in starts where start >= 0 && start + length <= characters.count {
                var word = characters[start..<(start + length)]
                word[index] = character
                guard let score = lexicon.score(of: String(word)), score > (best?.score ?? -.infinity) else { continue }
                best = Match(range: start..<(start + length), score: score)
            }
        }
        return best
    }

    private static func bestVariant(
        at index: Int, in characters: [Character], variants: [Character], lexicon: ChineseLexicon
    ) -> Character? {
        let current = characters[index]
        let original = bestWord(at: index, as: current, in: characters, lexicon: lexicon)
        var winner: (character: Character, score: Double)?
        for variant in variants where variant != current && !rejectedReplacements.contains(String([current, variant])) {
            guard let match = bestWord(at: index, as: variant, in: characters, lexicon: lexicon) else { continue }
            let wins: Bool
            if let original {
                // 原字已經組得成詞時，新寫法要在同一段組出明顯更常用的詞（瞭解 → 了解），
                // 或在別段組出分數高出一截的詞（單單隻是 → 只是）才換。
                let sameRange = bestWord(at: index, as: variant, in: characters, lexicon: lexicon, within: original.range)
                wins = (sameRange?.score ?? -.infinity) > original.score + sameWindowMargin
                    || match.score > original.score + crossWindowMargin
            } else {
                wins = true
            }
            if wins, match.score > (winner?.score ?? -.infinity) {
                winner = (variant, match.score)
            }
        }
        return winner?.character
    }
}
