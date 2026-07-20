# Go에서 Zig 0.16.0으로 전환하며 변경된 구현 사항 정리

본 문서는 Thorsten Ball의 저서 *Writing An Interpreter In Go*를 **Zig (v0.16.0)** 언어로 실습 및 포팅하면서, 두 언어의 철학과 시스템 설계적 차이로 인해 변경된 아키텍처 및 구현 기법들을 정리한 명세입니다.

---

## 1. 다형성 구현 방식의 차이 (인터페이스 vs Tagged Union)

*   **Go (인터페이스 기반)**: Go는 `ast.Node`, `ast.Statement`, `ast.Expression`을 암묵적 인터페이스(Implicit Interface)로 정의하여, `TokenLiteral() string` 등의 메서드를 가진 구조체라면 누구나 다형적으로 바인딩될 수 있도록 처리했습니다.
*   **Zig (Tagged Union 기반)**: Zig는 Go 스타일의 런타임 인터페이스가 없습니다. 대신 타입 안전성과 성능을 위해 명시적인 **태그가 달린 유니온(`union(enum)`)**을 사용합니다.
    *   다형적 메서드 호출은 컴파일 타임에 모든 분기를 전개하는 **`inline else` 스위치** 기법을 적용했습니다.
    *   더미 마커 메서드(예: `statementNode()`) 없이도 완벽한 타입 검증이 컴파일 시점에 완료됩니다.

```zig
// 예시: Statement 유니온에서 tokenLiteral() 전파
pub const Statement = union(enum) {
    let_statement: LetStatement,
    return_statement: ReturnStatement,
    expression_statement: ExpressionStatement,

    pub fn tokenLiteral(self: *const Statement) []const u8 {
        return switch (self.*) {
            inline else => |s| s.token.literal, // 컴파일 타임 덕 타이핑
        };
    }
};
```

---

## 2. 재귀적 AST 노드와 메모리 소유권 (힙 할당 및 수동 정리)

*   **Go (가비지 컬렉션)**: Go는 GC가 메모리를 관리하므로 구조체 필드에 다른 노드 포인터(예: `Right Expression`)를 직접 선언하고 자유롭게 인스턴스를 주고받아도 메모리 관리가 필요 없습니다.
*   **Zig (수동 메모리 관리와 재귀 노드 포인터)**: Zig는 컴파일 타임에 구조체의 크기를 알아야 하므로 구조체가 자기 자신을 값 타입 필드로 직접 가질 수 없습니다.
    *   **포인터화 (`*const Expression`)**: 중첩 표현식(예: Prefix, Infix 연산자 등)을 표현하기 위해 하위 노드 필드를 상수 포인터 타입(`*const Expression`)으로 정의했습니다.
    *   **옵셔널 포인터 (`?*const Expression`)**: 파싱이 완료되기 전이거나 문법 에러로 인해 값이 비어있을 수 있는 필드는 옵셔널 포인터로 선언하여 안전한 `null` 상태를 지원하도록 보완했습니다.
    *   **재귀적 `deinit` 구현**: AST 루트 노드(`Program`)부터 리프 노드까지 힙에 할당된 포인터 메모리들을 누수 없이 안전하게 해제하기 위해, 모든 AST 노드에 `deinit(allocator)` 메서드를 구현하여 재귀적으로 해제하도록 설계했습니다.

```zig
pub const LetStatement = struct {
    token: token.Token,
    name: Identifier,
    value: ?*const Expression, // 옵셔널 포인터 채택

    pub fn deinit(self: LetStatement, allocator: std.mem.Allocator) void {
        if (self.value) |val| {
            val.deinit(allocator);
            allocator.destroy(val); // 힙 메모리 직접 해제
        }
    }
};
```

---

## 3. Zig 0.16.0 I/O 및 커스텀 포맷팅 시스템

*   **I/O 진입점 개편**: Zig 0.16.0에서는 전역 `std.io.getStdIn()` 등이 제거되고, 프로그램 진입점인 `main(init: std.process.Init)`의 **`init.io`** 인스턴스를 통해 버퍼가 장착된 `Io.File.Reader` 및 `Io.File.Writer` 인터페이스를 제공하는 방식으로 표준 I/O 모델이 전면 개편되었습니다.
*   **포맷 메서드 서명(Signature) 간소화**: 과거의 복잡한 4개 매개변수 포맷 형태 대신, 0.16.0 규격에 맞춰 `pub fn format(self, writer: anytype) !void`와 같이 **오직 2개의 매개변수(self, writer)**만 받는 단순한 구조로 매핑했습니다.
*   **명시적 지정자 `{f}` 사용**: 단순히 `{}` 지정자를 쓰면 구조체의 필드 멤버들을 그대로 덤프하는 디버그 포맷이 작동합니다. 우리가 커스텀 정의한 `format` 출력을 사용하려면 **`{f}`** 지정자를 명시해야 정상적으로 호출되도록 작동 규칙이 수정되었습니다.

```zig
// Program 구조체의 커스텀 format 구현
pub fn format(self: Program, writer: anytype) !void {
    for (self.statements) |stmt| {
        try writer.print("{f}", .{stmt}); // {f}를 통해 자식의 format 명시적 호출
    }
}
```

---

## 4. Pratt Parser의 해시 테이블 제거 및 Switch 점프 최적화

*   **Go (런타임 해시 테이블)**: Go 책에서는 `prefixParseFns`, `infixParseFns` 맵을 사용해 각 토큰에 대응하는 파싱 함수를 런타임에 동적으로 바인딩했습니다.
*   **Zig (컴파일 타임 Switch 분기 최적화)**: Zig는 컴파일 타임 코드 전개 및 분기가 매우 강력합니다. 런타임 플러그인이 필요 없는 정적 컴파일 인터프리터의 정체성에 맞춰, 런타임 해시맵 조회를 과감히 걷어내고 **정적 switch 점프 테이블**을 적용했습니다.
    *   **성능 향상**: 해시 연산 및 해시 충돌 비용 없이 다이렉트 CPU 점프로 파싱 함수에 도달하므로 압도적인 속도를 냅니다.
    *   **안정성**: 해시맵이 사용하는 힙 메모리가 사라져 OOM(Out of Memory)과 `Parser.deinit` 시점의 메모리 해제 누수 위험이 원천 차단되었습니다.

```zig
// 런타임 해시맵 없이 switch 구문으로 즉시 점프
fn getPrefixParseFn(t: token.TokenType) ?PrefixParseFn {
    return switch (t) {
        .ident => parseIdentifier,
        .int => parseIntegerLiteral,
        .bang, .minus => parsePrefixExpression,
        else => null,
    };
}
```

---

## 5. 라이브러리 및 언어 사양 변경 사항 정리

*   **GeneralPurposeAllocator -> DebugAllocator**: Zig 0.16.0에서는 표준 디버깅 힙 관리의 명칭이 `std.heap.DebugAllocator`로 명명 및 통합되었습니다.
*   **Unmanaged ArrayList**: ArrayList 자료구조가 기본적으로 Unmanaged 방식으로 작동합니다. 즉, 해시맵이나 리스트가 할당자를 품고 다니지 않으므로, 모든 `append`, `toOwnedSlice`, `deinit` 등의 작업 시 인자로 `allocator`를 명시적으로 전달해야 합니다.
*   **소문자(snake_case) 상수 컨벤션**: Zig의 공식 코딩 컨벤션에 맞춰 모든 상수(enum 멤버 포함, 예: `Precedence.lowest`, `TokenType.semicolon` 등)와 필드명들을 소문자 `snake_case`로 완전하게 포팅하여 아키텍처 일관성을 유지했습니다.
