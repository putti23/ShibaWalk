# Wdrożenie współdzielenia spacerów

## Zacznij w panelu Supabase

1. Zaloguj się do [Supabase Dashboard](https://supabase.com/dashboard). Wybierz własną organizację i kliknij **New project**.
2. Wybierz plan **Free** i dostępny region UE. Nazwij projekt `ShibaWalk`. Wygeneruj silne hasło bazy i zapisz je w menedżerze haseł.
3. Po utworzeniu projektu odczytaj **Project URL** oraz **Publishable key** (`sb_publishable_…`) w oknie **Connect** lub w ustawieniach kluczy API. To publiczne wartości używane przez aplikację. Hasło bazy, **Secret key** i **service_role** pozostają w panelu lub w menedżerze haseł.
4. Użyj poniższej procedury, aby skonfigurować Sign in with Apple i wgrać migracje. App Store i dane Twoich użytkowników podłącz dopiero po próbie na fikcyjnych spacerach.

## Konfiguracja techniczna

1. Utwórz projekt Supabase w regionie UE i włącz Apple w **Authentication → Providers**. Jako natywny Client ID ustaw `pl.shibawalk.personal`. Pozostaw anonimowe logowanie wyłączone. W [Apple Developer](https://developer.apple.com/account/resources/identifiers/list) włącz **Sign in with Apple** dla tego App ID i odśwież profile podpisywania. [Konfiguracja natywna Supabase](https://supabase.com/docs/guides/auth/social-sign-in/auth-apple#using-native-sign-in-with-apple-in-swift)
2. Uruchom `supabase link --project-ref REF` i `supabase db push`. W **Exposed schemas** zachowaj schemat `public`. Funkcje RPC same kontrolują dostęp do prywatnego schematu `walk_sharing`.
3. Dla usuwania konta wygeneruj w Apple Developer klucz **Sign in with Apple** z dostępem do App ID. Ustaw `APPLE_CLIENT_ID`, `APPLE_TEAM_ID`, `APPLE_KEY_ID` i `APPLE_SIGNING_KEY` jako sekrety Edge Function. Wartość `APPLE_SIGNING_KEY` to treść pliku `.p8`. Wdróż `supabase functions deploy delete-sharing-account`. Funkcja sprawdza aktualny token konta, porównuje tożsamość z ponownym potwierdzeniem Apple, unieważnia token Apple i usuwa konto. Supabase dostarcza `SUPABASE_URL` oraz `SUPABASE_SERVICE_ROLE_KEY` jako sekrety funkcji. [Usuwanie konta i unieważnianie tokenów Apple](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple)
4. Z katalogu repozytorium wykonaj `swift tools/GenerateSharingAdminKey.swift /ścieżka/prywatna/shibawalk-admin.txt`. Wybierz ścieżkę poza repozytorium. Skrypt wypisze klucz publiczny i zapisze prywatny do nowego pliku z dostępem dla właściciela. Zabezpiecz kopię prywatnego klucza. Jest potrzebny do odczytu tras z istniejących grup.
5. Ustaw trzy publiczne wartości w konfiguracji kompilacji Xcode albo przekaż je do `xcodebuild`. Aplikacja umożliwia włączenie współdzielenia, kiedy otrzyma wszystkie trzy.

   | Ustawienie | Wartość |
   | --- | --- |
   | `SHARING_URL` | `https://<ref>.supabase.co` |
   | `SHARING_PUBLISHABLE_KEY` | Klucz Supabase zaczynający się od `sb_publishable_` |
   | `SHARING_ADMIN_PUBLIC_KEY` | Publiczny klucz X25519 wypisany przez skrypt |

6. Po pierwszym logowaniu administratora skopiuj jego **User UID** z Supabase Auth i wykonaj w SQL Editorze. Tabela dopuszcza jedno konto administracyjne.

   ```sql
   insert into walk_sharing.administrators (user_id)
   values ('<UUID właściciela>'::uuid);
   ```

7. Na iPhonie administratora otwórz **Ustawienia → Konto → Panel administracyjny** i zaimportuj prywatny plik z kroku 4. Aplikacja sprawdza zgodność z publicznym kluczem i przechowuje prywatny klucz w pęku kluczy tego urządzenia. Panel pokazuje zbiorcze statystyki i umożliwia odczyt poszczególnych tras. Odczyt zaszyfrowanej trasy jest rejestrowany w `walk_sharing.admin_route_access`.

## Działanie i zakres danych

- Współdzielenie jest domyślnie wyłączone. Po włączeniu, podaniu nazwy i zaakceptowaniu warunków aplikacja zapisuje nowe zakończone spacery z wybranej grupy, nawet z jednym opiekunem i poniżej progu Stravy. Warunki w wersji 2 obejmują starsze zapisy przypisane do własnej grupy psa. Aplikacja nie przenosi archiwum do grupy, do której opiekun dołączył z zaproszenia. Grupa jest przypisywana w chwili rozpoczęcia nagrania. Po dołączeniu poprzednie zapisy pozostają w poprzedniej grupie.
- [Warunki i prywatność po polsku](../docs/sharing-terms.pl.md) oraz [wersja angielska](../docs/sharing-terms.en.md) są dostępne też bezpośrednio w aplikacji.
- Schemat rozdziela psa, opiekuna, członkostwo i spacer. Aplikacja zakłada jednego domyślnego psa na konto. Konto może też dołączać do innych grup i wybierać aktywną grupę.
- Pełne ślady GPS, czas rozpoczęcia i zakończenia oraz pauzy są kompresowane i szyfrowane AES-256-GCM na iPhonie. Szyfrowanie uwierzytelnia identyfikator spaceru, grupy i autora. Przy zakładaniu grupy ten sam klucz jest szyfrowany dla administratora przez X25519 i HKDF-SHA-256. W bazie odrębnie zapisują się nazwa opiekuna, członkostwo, czas przesłania, dystans oraz początek i koniec potrzebne do ustalenia wspólnego spaceru. Tętno, dane Stravy i ustawienie domu zostają poza współdzieleniem.
- Dwa spacery różnych opiekunów tego samego psa tworzą wspólny wpis w statystykach, jeśli ich czasy pokrywają się w co najmniej 75% dłuższego spaceru, a krótszy dystans ma co najmniej 75% dłuższego. Baza zachowuje oba nagrania. Każdy autor ma dostęp do swojej kopii, pozostali opiekunowie widzą pierwszy zapis w bazie. Jeśli autor go usunie, pozostali zobaczą następną zachowaną kopię.
- Zaproszenie QR zawiera klucz grupy i jednorazowy token ważny 15 minut. Supabase przechowuje skrót tokenu i atomowo zużywa go przy dołączeniu. Każdy odczyt lub zapis opiekuna wymaga członkostwa, niezależnie od posiadanego klucza. Kod zawiera klucz, dlatego pokazuj go wyłącznie zapraszanej osobie. Klucze grup korzystają z synchronizowanego pęku kluczy Apple, jeśli jest włączony. Po utracie klucza opiekun może zeskanować świeże zaproszenie z urządzenia członka grupy, które klucz nadal posiada. Użytkownik, który utracił wszystkie kopie klucza i jest jedynym opiekunem, nie odzyska historii samym logowaniem Apple.
- iPhone zapisuje lokalnie zaszyfrowany stan pobranych zmian, ponawia wysyłkę oraz usuwanie po powrocie sieci i pobiera nowe zmiany po otwarciu aplikacji. Odświeżanie w tle jest planowane przez iOS. Dane pobrane na urządzenie mogą być widoczne bez sieci do chwili, gdy aplikacja potwierdzi utratę dostępu. Dane w panelu administracyjnym dotyczą przesłanych spacerów, a jego przedział ostatnich 7 dni opiera się na czasie przesłania do Supabase. [Zasady wykonywania zadań w tle](https://developer.apple.com/documentation/BackgroundTasks/choosing-background-strategies-for-your-app)
- Usunięcie zapisu przez autora usuwa zaszyfrowaną treść oraz podsumowanie z bieżącej bazy. Pozostaje znacznik usunięcia, który usuwa spacer u pozostałych i chroni przed odtworzeniem przez spóźnioną wysyłkę. Usunięcie konta dodatkowo usuwa profil, członkostwa i zaproszenia. Kopie zapasowe dostawcy mogą mieć własną retencję.

Wyniki statystyk zbiorczych pomijają nazwy, identyfikatory opiekunów i trasy. Same spacery pozostają powiązane z kontami autorów. Przed publikacją podaj w polityce prywatności i App Store Connect m.in. cel współdzielenia, zakres danych, dostęp administratora do tras i statystyki. Funkcja publicznej heatmapy wymaga odrębnego projektu prywatności. Przed wykorzystaniem tras do takiej mapy ustal podstawę przetwarzania, zakres odrębnej zgody i sposób agregacji chroniący adresy domowe i mało uczęszczane odcinki. [Prywatność w App Store](https://developer.apple.com/app-store/app-privacy-details/) · [RODO](https://eur-lex.europa.eu/eli/reg/2016/679/oj/eng/)

## Sprawdzenie przed uruchomieniem

- Przed wydaniem poproś agenta Codex `release_security` o przegląd commitu i sprawdź wynik **Database isolation** w GitHub Actions. Workflow sprawdza każdą PR, commit na `main` oraz tag `v*`. Po pierwszym przebiegu ustaw wymagany check **Database isolation** w regułach ochrony `main`. [GitHub — wymagane kontrole](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-protected-branches/about-protected-branches)
- Lokalnie można wykonać ten sam test w pustej instancji PostgreSQL 17 poleceniem `PGDATABASE=shibawalk_test bash supabase/test-scripts/run.sh`. Test korzysta z osobnych grup i fikcyjnych kont, sprawdza odczyt, zapis, usuwanie, uprawnienia administratora, zaproszenia i widoczność obu kopii tego samego spaceru.
- Na dwóch urządzeniach zaloguj dwa osobne konta Apple. Zapisz krótki spacer w grupie jednoosobowej, dołącz z drugiego telefonu za pomocą QR, sprawdź nazwę autora i pełną trasę. Drugie konto powinno otrzymać odmowę próby usunięcia cudzego spaceru. Usuń go na pierwszym urządzeniu i sprawdź, czy znika na drugim po synchronizacji. Przetestuj także kolejkę bez sieci, ponowne użycie kodu, wczytanie klucza administratora i usunięcie konta.

## Publiczne trasy

Prywatne grupy używają schematu `walk_sharing`. Jawnie zgłoszone kopie tras oraz zdjęcia są zapisywane oddzielnie w `walk_discovery`. Tabele są niewystawione bezpośrednio przez Data API. Publiczna wyszukiwarka i szczegóły zwracają wyłącznie zatwierdzone materiały. Baza odrzuca więcej niż dwa zdjęcia lub zdjęcie większe niż 1 MB po odkodowaniu.

Administrator ma ekran **Ustawienia → Moderacja tras** z kolejką nowych zgłoszeń i trasami zgłoszonymi przez innych użytkowników. Akceptacja udostępnia trasę na mapie, a odrzucenie usuwa ją z wyników. Autor może ją wycofać, a usunięcie konta usuwa również jego zgłoszenia i publikacje.

## Konto i treści społeczności

Logowanie Apple i akceptacja regulaminu zapisują profil bez włączania współdzielenia prywatnych spacerów. Migracja kont i treści społeczności ogranicza zdjęcia na poziomie bazy, zachowuje jedną ocenę użytkownika na miejsce lub trasę i wymaga roli administratora do moderacji. Limity wybiegów obejmują istniejące zdjęcia katalogowe. Przy aktualizacji katalogu uzupełnij rejestr wybiegów oraz liczbę ich zdjęć w kolejnej migracji.

Usunięcie własnych aktywności czyści zakończone spacery, publikacje i treści użytkownika. Znacznik czasu usuwa wcześniejsze zapisy przy następnej synchronizacji i blokuje ponowne wgranie starych spacerów. Testy lokalne sprawdzają konta, uprawnienia moderatorskie, limity zdjęć oraz zakres usuwania.

## Wydajność zapytań przed wydaniem

GitHub Actions odtwarza migracje i na danych syntetycznych sprawdza promień 10 km, limit 10 tras, użycie indeksu przestrzennego, historię grupy po pięć wpisów, przyrostowe pobieranie zmian i paczki zapisu do pięciu spacerów. W kolejce moderacji zdjęcia pobierają się po otwarciu podglądu wpisu. Agent `release_performance` sprawdza także nowe ścieżki wywołań przed wydaniem.

## App Review w jednym projekcie

Build 1.7 (15) korzysta z osobnego projektu recenzenckiego. Nie wdrażaj tam poniższych migracji i utrzymuj go do zakończenia recenzji 1.7. Wersja 1.8 (16) używa adresu i klucza publicznego tego samego projektu dla obu rodzajów kont. Klucz publiczny do szyfrowania kluczy grup demo podaje się osobno w `SHARING_REVIEW_ADMIN_PUBLIC_KEY`.

1. Przetestuj migracje `20261209100000_review_schema.sql` i `20261209101000_route_review_accounts.sql` na jednorazowej bazie. Pierwsza odtwarza schematy demo narzędziem `tools/generate-review-schema.py`. Druga zachowuje nazwy i argumenty RPC oraz wybiera schemat w bazie na podstawie konta. Przy zmianach w funkcjach i strukturze danych przygotuj migrację dla obu schematów i uruchom test `review_isolation.sql`.
2. Do docelowego Supabase utwórz dwa nowe konta recenzenckie i osobne konto przykładowej trasy przez Supabase Auth Admin API. Dla każdego podaj `email`, silne `password`, `email_confirm: true` i `app_metadata: {"shibawalk_review": true}`. Nie ustawiaj tego pola na istniejącym koncie produkcyjnym. Zwykłe konta są dopuszczane do danych produkcyjnych na podstawie zaufanego dostawcy `apple`. Konta e-mail bez oznaczenia demo i wywołania anonimowe nie mają dostępu do danych spacerów. Przed wdrożeniem sprawdź konfigurację dostawców i rejestracji. [Metadane i uprawnienia w Supabase Auth](https://supabase.com/docs/guides/auth/managing-user-data)
3. Uruchom `psql -X -v ON_ERROR_STOP=1 -v review_author=UUID_KONTA_PRZYKŁADU -f tools/seed-review-route.sql` z bezpiecznie ustawionym połączeniem do docelowej bazy. Polecenie dodaje opublikowaną przykładową trasę tylko do schematu demo. Uwierzytelnij oba konta recenzenckie i sprawdź trasę w zakładce Wyszukaj, współdzielenie i usuwanie aktywności przed podaniem nowych danych Apple.
4. Zsynchronizuj wdrożenie z wymianą klienta. Od tej migracji wyszukiwanie i szczegóły publicznych tras wymagają sesji. W buildzie 1.7 (15) pierwsze wyszukiwanie wysyła żądanie anonimowe i po wdrożeniu tej migracji wymaga aktualizacji aplikacji. Stary projekt recenzencki można wstrzymać po zakończeniu recenzji 1.7 i potwierdzeniu działania nowego konta demo.
