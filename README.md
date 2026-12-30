# Shiba Walk

Shiba Walk rejestruje spacery i wędrówki na iPhonie. W aplikacji wybierasz typ aktywności, widzisz czas i dystans, zapisujesz trasę GPS i sprawdzasz wysyłkę do Strava. Projekt jest napisany w SwiftUI i używa systemowych bibliotek iOS.

## Instalacja na własnym iPhonie

Przygotuj iPhone’a z iOS 17 lub nowszym oraz Maca z Xcode 16 lub nowszym. Użyj wersji Xcode obsługującej iOS zainstalowany na iPhonie.

1. Rozpakuj projekt i otwórz **ShibaWalk.xcodeproj** w Xcode.
2. W **Xcode → Settings → Accounts** zaloguj się zwykłym kontem Apple. W projekcie wybierz target **ShibaWalk**, a w **Signing & Capabilities** zaznacz **Automatically manage signing** i wybierz **Personal Team**. Jeśli identyfikator jest zajęty, ustaw własny **Bundle Identifier**, np. `pl.twojanazwa.shibawalk`. Używaj tego samego identyfikatora przy kolejnych instalacjach, żeby zachować dziennik.
3. Podłącz iPhone’a kablem, odblokuj go i potwierdź zaufanie do Maca. W Xcode wybierz schemat **Shiba Walk** i swój iPhone, a następnie naciśnij **Run ▶**.
4. Gdy iOS poprosi o tryb deweloperów, włącz go w **Ustawienia → Prywatność i ochrona → Tryb dewelopera**, potwierdź po restarcie i ponownie uruchom projekt z Xcode.
5. Jeśli Xcode zgłosi problem z uprawnieniem HealthKit przy podpisywaniu, wybierz schemat **Shiba Walk (bez HealthKit)**. Ten wariant obsługuje nagrywanie i wysyłkę trasy.

Od wersji 1.7 kompilacja wymaga konfiguracji Supabase i uprawnienia Sign in with Apple dla identyfikatora aplikacji. ShibaWalk zachowuje sesję po pierwszym zalogowaniu przez Apple i zaakceptowaniu regulaminu. Do lokalnej kompilacji można opcjonalnie dodać prywatny zestaw zdjęcia `ShibaWalk/Assets.xcassets/WelcomeDog.imageset`. Domyślnie ekran używa grafiki Shiba dołączonej do projektu. [Konfiguracja backendu](supabase/README.md)

Profil darmowego **Personal Team** wygasa po 7 dniach. Odnów go przez ponowne **Run ▶** w Xcode. [Apple – konto deweloperskie](https://developer.apple.com/help/account/basics/about-your-developer-account) · [Apple – tryb deweloperów](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)

## Połączenie ze Stravą

Strava wymaga aktywnej subskrypcji na koncie, z którego tworzysz własną aplikację API. Nagrywanie GPS i dziennik działają również bez połączonego konta. [Strava – wymagania dotyczące aplikacji API](https://developers.strava.com/docs/getting-started/)

1. Na swoim koncie otwórz [panel API Strava](https://www.strava.com/settings/api) i zarejestruj aplikację. W polu **Authorization Callback Domain** wpisz `localhost`.
2. W Shiba Walk przejdź do **Ustawienia → Strava → Konto**. Wklej **Client ID** i **Client Secret** z panelu. Dotknij **Połącz ze Strava**, zaloguj się i zezwól na zapisywanie aktywności. Aplikacja używa osobistych danych klienta i zapisuje je wraz z tokenami w pęku kluczy tego iPhone’a. Nie udostępniaj swojego **Client Secret**.
3. W **Ustawienia → Strava → Minimalny czas** ustaw próg wysyłki dla kolejnych zapisów. Domyślna wartość to 10 minut. Powyżej progu i przy jego osiągnięciu aplikacja prześle plik FIT z wybranym typem aktywności. Krótsze trasy początkowo pozostaną oznaczone jako **Tylko w dzienniku**. Każdy niewysłany własny spacer możesz wysłać ręcznie w jego szczegółach przyciskiem **Wyślij do Stravy**, także poniżej ustawionego progu. Liczy się zapisany czas po ewentualnym przycięciu bezruchu. Dziennik pokaże potwierdzenie i link po przetworzeniu pliku przez Stravę. Po utracie połączenia wysyłkę można ponowić w dzienniku lub wznowić przez otwarcie aplikacji. Widoczność aktywności wynika z ustawień konta Strava. [Strava – autoryzacja](https://developers.strava.com/docs/authentication/) · [Strava – import plików](https://developers.strava.com/docs/uploads/)

W **Ustawienia → Strava** ustaw osobne nazwy spaceru i wędrówki. Domyślna nazwa spaceru to **Spacer z psem**. Wybrany typ aktywności jest zapisany w pliku FIT.

Stuknij mapę w trakcie nagrania, aby zobaczyć kroki, czas i dystans oraz przejść do przycisków pauzy, wznowienia, zakończenia i odrzucenia. Czas na pauzie nie wlicza się do progu wysyłki, a przemieszczenie w przerwie nie zwiększa dystansu. Podczas nagrywania stuknij **Odrzuć nagranie**, aby zakończyć i skasować bieżącą trasę. W dzienniku stuknij aktywność, aby zobaczyć jej ślad GPS na mapie. Przycisk **Usuń z dziennika** kasuje wpis z tego iPhone’a.

## Automatyczne nagrywanie

W sekcji **Uprawnienia** włącz **Ruch i sprawność** oraz dostęp do dokładnej lokalizacji **Zawsze**. Jeśli iOS najpierw pokaże opcję **Podczas używania**, przyznaj ją, a następnie ustaw **Zawsze** w ustawieniach iPhone’a. Włącz **Automatyczny start** i noś iPhone’a przy sobie.

- W **Ustawienia → Strefy startu** dodaj punkty i ich promienie, aby kroki mogły uruchomić nagranie tylko w wybranych obszarach. Bez dodanych stref autostart jest dostępny wszędzie poza strefą domu.
- Wykryte połączenie z Wi-Fi blokuje autostart. Ręczny Start działa także w domu i przy Wi-Fi. Ręcznie rozpoczęte nagranie może się automatycznie zakończyć dopiero po 10 minutach aktywnego czasu. **Ustawienia → Dziennik zdarzeń** pokazuje ostatnie 100 wpisów z przyczynami startu, pominięcia i zakończenia.
- Domyślne progi to co najmniej **50 kroków w ciągu 2 minut** do rozpoczęcia oraz mniej niż **20 kroków w ciągu 5 minut** do zakończenia. Progi i okna mają osobne ustawienia.
- Próg kroków uruchamia autostart. Ciągły GPS działa podczas nagrywania i zatrzymuje się po jego zakończeniu. Przy zakończeniu z powodu bezruchu aplikacja przycina czas i punkty GPS do końca ostatniego przedziału z krokami, z rozdzielczością około 10 sekund zależną od danych krokomierza.
- W **Ustawienia → Dom** ustaw punkt na mapie i promień. Autostart jest wstrzymany w strefie domu. Po osiągnięciu progu kroków jednorazowy odczyt musi potwierdzić, że jesteś poza strefą. Start ręczny jest nadal dostępny w strefie. Włącz opcję zakończenia po powrocie, jeśli trasa ma się zakończyć po wyjściu i ponownym wejściu do strefy.
- Od 1.9.1 przy uprawnieniu „Zawsze” autostart korzysta z opuszczenia strefy domu i systemowego monitorowania istotnych zmian położenia. Te zdarzenia mogą wybudzić aplikację. Wykryte rozłączenie Wi-Fi przyspiesza sprawdzenie kroków, kiedy aplikacja działa. iOS nie gwarantuje wybudzenia w chwili utraty sieci. Po zdarzeniu aplikacja może ponowić kontrolę po 9 sekundach. Sprawdza kroki, połączenie z Wi-Fi i w razie potrzeby bieżącą pozycję względem stref. Dane z monitorowania zmian nie są dopisywane do trasy. Wskaźnik lokalizacji może się pojawiać między spacerami.
- Włącz odświeżanie aplikacji w tle. Dziennik pokazuje przyczynę sprawdzenia, liczbę kroków i blokady. Wyłączenie autostartu zatrzymuje dodatkowe monitorowanie. Podczas nagrywania i pauzy ten mechanizm jest wyłączony. [Apple – zmiany położenia](https://developer.apple.com/documentation/corelocation/cllocationmanager/startmonitoringsignificantlocationchanges%28%29) · [Apple – aktualizacje krokomierza](https://developer.apple.com/documentation/coremotion/cmpedometer/startupdates%28from%3Awithhandler%3A%29)

Na ekranie blokady i w Dynamic Island widać czas oraz dystans aktywnego nagrania. Po zakończeniu lub odrzuceniu nagrania Live Activity znika. Po autostarcie w tle iOS pokaże ją po otwarciu aplikacji. Jeśli pierwszym językiem systemu jest polski, aplikacja działa po polsku. W pozostałych przypadkach wybiera angielski.

W schemacie z HealthKit możesz w **Ustawienia → Zdrowie** zezwolić na odczyt i wysłanie tętna do Strava. Aplikacja dołączy próbki z przedziału aktywności dostępne w Zdrowiu przy wysyłce. Garmin Connect synchronizuje dane po synchronizacji zegarka. W przypadku tętna z aktywności mierzonej na zegarku Garmin opisuje udostępnianie wartości najwyższej i najniższej. Przy braku próbek prześle się sama aktywność. [Garmin – dane udostępniane do Zdrowia](https://support.garmin.com/en-US/?faq=lK5FPB9iPF5PXFkIpFlFPA)

## Pierwszy test na iPhonie

1. Rozpocznij spacer przyciskiem **Start**, przejdź krótki odcinek i dotknij **Zakończ**. Otwórz wpis w dzienniku i sprawdź czas, dystans oraz mapę. Potwierdzenie wysyłki sprawdzisz po zapisaniu spaceru trwającego co najmniej tyle, ile wskazuje ustawiony próg.
2. Włącz autostart, zablokuj ekran i przejdź odcinek wystarczający do przekroczenia progu. Po zatrzymaniu odczekaj pełne okno bezruchu, a potem sprawdź czas końca w dzienniku.
3. Ustaw punkt domu, rozpocznij trasę, wyjdź poza promień i wejdź z powrotem. Przy braku sieci sprawdź przycisk **Ponów** po jej przywróceniu.

## Współdzielenie spacerów

W wersji 1.5 (7) ekran **Ustawienia → Współdzielenie spacerów** umożliwia zapis nowych spacerów w prywatnej grupie psa, zapraszanie opiekunów jednorazowym kodem QR oraz pobieranie historii grupy. Spacery są przypisane do autora, a pełne ślady GPS są szyfrowane przed wysłaniem. Wersja z konfiguracją Supabase udostępnia też panel statystyk i tras dla jednego administratora.

[Wdrożenie Supabase, bezpieczeństwo i testy](supabase/README.md)

## Apple Fitness

W kompilacji z HealthKit włącz **Ustawienia → Apple Fitness → Zapisuj spacery w Apple Fitness**. Nowe spacery i wędrówki nagrane na tym iPhonie mogą być zapisane w Zdrowiu wraz z dystansem i trasą. ShibaWalk sprawdza treningi udostępnione przez Zdrowie, aby pominąć aktywność już widoczną w Fitness. Starszą aktywność możesz zapisać osobno przyciskiem **Zapisz w Apple Fitness** w jej szczegółach.

## Publiczne spacery i wybiegi

W wersji 1.6 możesz zgłosić własny ślad GPS z opisem i maksymalnie dwoma zdjęciami w szczegółach aktywności. Aplikacja zapisuje pomniejszone pliki JPEG do 1 MB każdy. Zatwierdzone trasy pojawiają się w zakładce **Wyszukaj**. W **Ustawienia → Konto → Moje publikacje** zobaczysz status i możesz wycofać trasę.

Opinie o wybiegach oraz komentarze i zdjęcia do tras są widoczne po moderacji. Na wybieg przypada łącznie do pięciu zdjęć. W trasie bez zdjęć autora użytkownicy mogą dodać łącznie dwa. Każdy użytkownik może wystawić i zmienić własną ocenę od 1 do 5 gwiazdek.

W **Ustawienia → Konto → Usuń wszystkie moje aktywności** możesz usunąć własne zakończone spacery, publikacje, wpisy, zdjęcia oraz oceny z ShibaWalk. Sekcja **Konto** pokazuje administratorowi również statystyki i kolejki moderacji.

[Katalog wybiegów i weterynarzy w Polsce, źródła i licencja](docs/poland.md)


### Sprawdzenie autostartu w wersji 1.9.1

Na macOS uruchom test reguł z katalogu projektu.

```bash
swiftc ShibaWalk/Core/{AppLanguage,Activity,SharingCrypto}.swift tools/AutoStartCheck.swift -o /tmp/shibawalk-autostart && /tmp/shibawalk-autostart
```

Na iPhonie otwórz ShibaWalk po aktualizacji, pozostaw w tle i zablokuj ekran. Wyjdź poza strefę domu i zasięg Wi-Fi. Przejdź co najmniej ustawioną liczbę kroków w wybranym oknie. Porównaj czas w dzienniku z godziną ponownego otwarcia. Sprawdź też brak startu po samej utracie Wi-Fi w domu. Czas wybudzenia zależy od iOS.
