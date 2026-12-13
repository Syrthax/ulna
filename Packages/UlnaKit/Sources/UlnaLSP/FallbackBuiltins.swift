import Foundation
import UlnaCore

/// Names every program can use without declaring them (`print`, `int`, `console`…), offered when no language
/// server answers. Without these a new file has nothing to suggest on its first line.
public enum FallbackBuiltins {
    public static func names(for language: LanguageID) -> [String] {
        switch language.rawValue {
        case "python":
            return split("""
            print len range int str float input bool list dict set tuple frozenset bytes bytearray complex type object
            open abs all any bin chr dir divmod enumerate eval exec filter format getattr hasattr hash help hex id
            isinstance issubclass iter map max min next oct ord pow repr reversed round setattr slice sorted sum super
            vars zip callable classmethod staticmethod property globals locals memoryview ascii compile delattr
            Exception ValueError TypeError KeyError IndexError RuntimeError StopIteration AttributeError ImportError
            OSError FileNotFoundError ZeroDivisionError NotImplementedError __name__ __init__ self
            """)
        case "javascript", "javascriptreact", "typescript", "typescriptreact":
            return split("""
            console document window process require module exports setTimeout setInterval clearTimeout clearInterval
            fetch parseInt parseFloat isNaN JSON Math Date Array Object String Number Boolean Promise Map Set WeakMap
            Symbol RegExp Error TypeError Intl URL localStorage sessionStorage alert prompt confirm structuredClone
            queueMicrotask globalThis Buffer
            """)
        case "java":
            return split("""
            System String Integer Double Long Boolean Character Math Object List ArrayList Map HashMap Set HashSet
            Scanner Arrays Collections Optional StringBuilder Exception RuntimeException Thread Random LinkedList
            Deque ArrayDeque Queue Stack Iterator Override
            """)
        case "c", "objective-c":
            return split("""
            printf scanf malloc calloc realloc free strlen strcpy strcmp strcat memcpy memset fopen fclose fgets fputs
            puts getchar putchar sizeof NULL size_t FILE exit abs atoi rand srand
            """)
        case "cpp", "objective-cpp":
            return split("""
            std cout cin cerr endl string vector map set unordered_map unordered_set pair make_pair sort printf scanf
            malloc free size_t nullptr unique_ptr shared_ptr make_unique make_shared move min max swap getline
            """)
        case "go":
            return split("""
            fmt Println Printf Sprintf Errorf len cap make new append copy delete panic recover string int int64
            float64 bool byte rune error nil
            """)
        case "rust":
            return split("""
            println print format vec Vec String Option Some None Result Ok Err Box Rc Arc HashMap HashSet panic assert
            assert_eq unwrap expect
            """)
        case "swift":
            return split("""
            print String Int Double Bool Array Dictionary Set Optional Character fatalError assert precondition
            Foundation Date URL Data
            """)
        case "ruby":
            return split("puts print gets require attr_accessor attr_reader nil Array Hash String Integer Float")
        case "php":
            return split("echo print_r var_dump isset empty count strlen array_map array_filter implode explode")
        default:
            return []
        }
    }

    /// Keywords that cannot start a value, so they are noise right after `=`, `(` or `,`.
    public static func nonValueKeywords(for language: LanguageID) -> Set<String> {
        switch language.rawValue {
        case "python":
            return ["in", "is", "and", "or", "as", "import", "from", "elif", "else", "except", "finally", "def", "class",
                    "pass", "break", "continue", "with", "while", "for", "global", "nonlocal", "assert", "del", "raise",
                    "try", "return", "if"]
        default:
            return []
        }
    }

    private static func split(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }
}
