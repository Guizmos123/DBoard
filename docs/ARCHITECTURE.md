# Architecture

## Connexion Home Assistant — décision A02-A

HAKit a été audité avant implémentation. Il est disponible avec Swift Package Manager et fournit une configuration URL/token, une machine d'états, des mocks et une reconnexion. Sa version publiée déclare toutefois Swift 5.3, repose largement sur des callbacks et dépend de Starscream. Son adaptation à la concurrence stricte de Swift 6 demanderait des contournements non justifiés pour ce premier lot.

Dboard utilise donc une couche minimale fondée sur `URLSessionWebSocketTask`, exclusivement Apple. Le protocole `HomeAssistantClient` isole l'interface du transport. `WebSocketTransport` rend l'authentification simulable sans serveur. Aucun `@unchecked Sendable` ni `@preconcurrency` n'est utilisé.

Le token longue durée est stocké comme mot de passe générique dans le Keychain avec `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Il reste disponible après le premier déverrouillage, n'est pas migré vers un autre appareil et la synchronisation iCloud est désactivée. Seule l'URL normalisée est conservée dans `UserDefaults`.

ATS n'est pas désactivé globalement. `NSAllowsLocalNetworking` autorise les hôtes locaux pris en charge par iOS. Dboard refuse une URL HTTP externe ; HTTP n'est accepté que pour `localhost`, `.local`, les adresses loopback, privées IPv4 et link-local IPv6. Les serveurs externes doivent utiliser HTTPS/WSS.

## Résilience réseau — A02-B

`HomeAssistantClientModel` est l'unique coordinateur de connexion. Il possède au plus un transport WebSocket et sérialise les connexions, déconnexions, reprises et remplacements de configuration. `HAEndpointResolver` ordonne les endpoints : local en premier, distant ensuite lorsque le basculement automatique est activé. Un endpoint n'est retenu qu'après `auth_ok`, jamais après une simple ouverture réseau.

Une erreur temporaire déclenche un backoff exponentiel de 1, 2, 4 secondes, jusqu'à 30 secondes, avec un jitter de ±20 %. Une connexion authentifiée stable pendant 10 secondes remet le compteur à zéro. Les délais de réception initiale et d'authentification sont distincts, respectivement 8 et 10 secondes. `auth_invalid` est permanent et ne déclenche aucune boucle.

`NWPathMonitor` ne prouve pas la joignabilité de Home Assistant. Il suspend les tentatives en absence totale de chemin et déclenche une réévaluation à sa restauration. Un changement d'interface avec un chemin toujours disponible ne coupe pas un socket fonctionnel.

En arrière-plan, Dboard annule les tâches et ferme volontairement le socket sans promettre une exécution permanente. Au retour au premier plan, une nouvelle authentification est effectuée. La configuration conserve une URL locale et une URL distante facultatives, avec au moins une adresse obligatoire. Le token Keychain reste unique et partagé.

Les configurations A02-A stockées sous `homeAssistant.serverURL` sont migrées vers un JSON `Codable` versionné dans les préférences. Cette migration ne lit, ne remplace et ne supprime jamais le token Keychain.

ATS demeure actif. `NSAllowsLocalNetworking` est la seule exception globale : sur iOS 17 et versions ultérieures, Apple indique qu'elle couvre les domaines non qualifiés, `.local` et les adresses IPv4/IPv6. Aucune charge arbitraire n'est autorisée. Dboard ajoute aussi la description d'usage du réseau local requise par iOS. Une URL HTTP externe est refusée avant toute connexion ; TLS et l'évaluation système des certificats restent inchangés.

## Cible à venir

- HAKit pourra être réévalué si son modèle de concurrence évolue.
- Le réseau sera isolé derrière une abstraction `HomeAssistantClient`.
- Le token sera conservé dans le Keychain.
- Les connexions locale et distante sont prises en charge ; leur exploitation par les entités viendra en A03.
- Un store observable exposera les entités à l'interface.
- Swift Charts servira à produire les graphiques.
- `DashboardKit` et `CardKit` structureront respectivement les tableaux de bord et les cartes.
- Les configurations seront sérialisées dans un JSON `Codable` versionné.
- Les cartes SwiftUI resteront strictement séparées de la couche réseau.

Les frontières, protocoles et dépendances concrètes seront introduits dans les lots concernés.
