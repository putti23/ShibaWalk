# ShibaWalk w App Store

## Polski

**Podtytuł**

Spacery z psem i wybiegi

**Tekst promocyjny**

Odkrywaj publiczne trasy i wybiegi. Nagrywaj spacery z psem, dziel się nimi z rodziną i zapisuj aktywności w Stravie lub Apple Fitness.

**Opis**

Z ShibaWalk zapisujesz spacery i wędrówki z psem. Na mapie zobaczysz ślad GPS, a w historii sprawdzisz czas oraz pokonany dystans.

**Znajdź publiczny spacer lub wybieg.** Otwórz zakładkę Wyszukaj, żeby znaleźć trasy udostępnione przez innych opiekunów w pobliżu. Możesz też zgłosić do publikacji własną trasę. Znajdź wybiegi i placówki weterynaryjne w Polsce. Zobacz, jak do nich dotrzeć, zadzwoń do gabinetu i sprawdź opinie innych opiekunów.

**Współdziel spacery z rodziną.** Zaproś domowników kodem QR do prywatnej grupy opiekunów. Każdy może dodać swój spacer i zobaczyć trasy udostępnione w grupie.

**Rozpoczynaj nagrywanie automatycznie.** Włącz autostart, aby ShibaWalk używał kroków do wykrywania rozpoczęcia spaceru. W ustawieniach możesz ustalić własne strefy startu i zasady zakończenia aktywności. Autostart wymaga odpowiednich uprawnień do ruchu i lokalizacji.

**Wysyłaj spacery do Stravy i Apple Fitness.** Po połączeniu konta Strava możesz wysłać wybrany spacer. Możesz też zapisać aktywność w aplikacji Zdrowie, aby pojawiła się w Apple Fitness.

**Słowa kluczowe**

spacer,pies,wybieg,trasa,gps,kroki,wędrówka,opiekun,mapa,pupile

## English (U.S.)

**Subtitle**

Dog walks, routes & parks

**Promotional text**

Find public walks and dog parks, record walks with your dog, share them with your family, and export activities to Strava or Apple Fitness.

**Description**

ShibaWalk records walks and hikes with your dog. See your GPS track on the map and check your time and distance in your walk history.

**Find public walks and dog parks.** Open Search to find nearby routes shared by other dog caregivers. You can also submit a route of your own for publication. Explore dog parks and veterinary practices across Poland. Get directions, call a clinic and see reviews from other caregivers.

**Share walks with your family.** Invite household members to a private caregiver group with a QR code. Each person can add their own walk and see routes shared with the group.

**Start recording automatically.** Turn on auto-start so ShibaWalk can use your steps to detect the start of a walk. Set your own start zones and rules for ending an activity. Auto-start requires motion and location permissions.

**Send walks to Strava and Apple Fitness.** Connect your Strava account to upload a walk. You can also save an activity to Apple Health so it appears in Apple Fitness.

**Keywords**

dog,walk,dogpark,gps,steps,hiking,caregiver,map,pet,route,tracker

## Co nowego w wersji 1.9

Wyszukaj 595 wybiegów i 241 gabinetów weterynaryjnych we wszystkich województwach. Zapisuj ulubione trasy i podążaj ich śladem podczas spaceru. Dodaj osobny profil dla każdego psa i zaproś jego opiekunów. Możesz też poprawić czas i dystans spaceru oraz wyciszyć wpisy w aktualnościach Stravy.

## What’s New in 1.9

Find 595 dog parks and 241 veterinary practices across all 16 regions of Poland. Save favorite routes and follow them on the map while walking. Create a profile for each dog and invite their caregivers. You can also correct walk duration and distance, and mute activities in the Strava feed.

## App Review

Build 1.7 (15) uses the separate App Review project and its existing accounts. Keep that project active until its review ends.

From 1.8 (16), both sign-in flows use `SHARING_URL` and `SHARING_PUBLISHABLE_KEY`. Set `SHARING_REVIEW_ADMIN_PUBLIC_KEY` to a separate Curve25519 public key to show the demo entrance. Keep the private key and reviewer passwords off the client and out of Git. Provision the reviewer accounts in the shared project and verify both sign-ins before entering their new credentials in App Store Connect. See the [Supabase deployment notes](../supabase/README.md#app-review-w-jednym-projekcie).

Suggested App Review notes

> On the welcome screen, accept the terms and select **App Review demo**. Use the username and password in App Review Information. This account uses a separate environment with sample data. Regular accounts use Sign in with Apple.
>
> On Start, tap **Add a sample walk**. Open it in **History** to see its GPS map and to test submitting a route. Open **Search** to find the sample riverside route and browse dog parks around Kraków. Public submissions go into moderation.
>
> To test caregiver sharing, open **Settings**, enable walk sharing and enter a display name on two devices. Sign in with the second demo account on the second device. On one device choose **Invite a new caregiver** and on the other choose **Join a caregiver group** to scan the QR code. **Sign out of demo** is in Settings. Strava exports require a connected Strava account. Apple Fitness export uses the device’s Apple Health permission. Use a real device for motion detection, background GPS and Live Activities.
