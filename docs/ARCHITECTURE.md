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

## Catalogue d’entités et temps réel — A03-A

La connexion authentifiée A02 reste l’unique WebSocket. Un routeur acteur lui attribue une identité de session et corrèle chaque commande par identifiant monotone. Il distribue `result`, `event` et `pong`, applique un délai par requête et libère requêtes et abonnements lors d’une annulation, d’une erreur ou d’une déconnexion. Les messages d’une ancienne session sont ignorés.

Après chaque `auth_ok`, `EntitySyncCoordinator` charge le registre d’affichage puis privilégie `subscribe_entities`. Son instantané compact et ses deltas alimentent `HAEntityStore`, source observable centrale et indexée par `entity_id`. Si cette commande n’est pas disponible, l’abonnement `state_changed` est installé avant `get_states`; les événements reçus pendant l’instantané sont tamponnés puis rejoués, ce qui évite une fenêtre de perte.

Le catalogue rapproche les états accessibles du registre `config/entity_registry/list_for_display`. Une entité sans appareil, zone ou entrée de registre reste consultable sous forme dégradée. Les données restent en mémoire et passent à l’état obsolète hors ligne ; une reconnexion recrée les abonnements de la nouvelle session et resynchronise intégralement.

Les attributs conservent leurs types JSON et les valeurs `unknown`/`unavailable` restent des états explicites. L’écran de diagnostic n’affiche jamais le token et masque les attributs dont le nom suggère un secret.

## Moteur de commandes Home Assistant — A03-B

`HACommandClient` est la seule façade d’écriture. Elle accepte uniquement les commandes typées `light`, `switch`, `scene` et `script` prévues par le produit, valide le domaine, la disponibilité et les capacités avant de construire une commande WebSocket officielle `call_service`. Elle réutilise le client authentifié A02 et l’identifiant de sa session active ; aucune seconde connexion, file persistante ou commande générique n’est exposée.

Une réponse positive de Home Assistant produit d’abord l’état « acceptée ». Pour les lumières et interrupteurs, la confirmation exige ensuite un état attendu différent de l’instantané antérieur et provenant de la même session. Les scènes et scripts restent « acceptés », sans prétendre que leurs effets sont terminés. Un délai, une déconnexion ou un changement de session après transmission donne un résultat non confirmé et ne provoque jamais de nouvel envoi.

Les transmissions sont sérialisées par entité, tandis que des entités différentes restent indépendantes. Le curseur de luminosité utilise un debounce à horloge injectable, annule les valeurs intermédiaires et envoie explicitement sa valeur finale. Une génération par entité empêche le résultat tardif d’une ancienne commande d’écraser une commande plus récente.

Le diagnostic du catalogue ne propose des contrôles que pour les quatre domaines autorisés. Les scènes et scripts exigent une confirmation utilisateur ; aucun contrôle sensible de serrure, portail, garage ou alarme n’est généré.

## Système d’icônes — ICONS-01

`DboardIcon` est le format `Codable`, `Hashable` et `Sendable` conservé dans les futures configurations : il distingue une ressource SF Symbols d’un identifiant Material Design Icons normalisé. `DboardIconView` garantit une boîte optique stable, applique les états actif, inactif et indisponible, et fournit toujours un symbole de secours. Le fond reste sous la responsabilité du composant parent.

`HAIconResolver` applique les priorités suivantes : personnalisation Dboard valide, représentation imposée par la carte, `device_class` connu, attribut MDI Home Assistant effectivement embarqué, domaine connu, puis fallback générique. Une entité indisponible reçoit le symbole explicite `wifi.slash`. La résolution est pure et n’effectue aucun accès réseau.

Le complément MDI comprend quatre ressources vectorielles locales : `garage`, `gate`, `heat-pump` et `solar-power-variant`. Elles proviennent de `MaterialDesign-SVG` 7.4.47 de Pictogrammers, sous licence Apache 2.0 ; aucune police, marque ou bibliothèque complète n’est incluse. Les SVG sont placés dans des imagesets Xcode avec rendu template et préservation vectorielle. Pour ajouter une icône, vérifier sa licence et son absence de marque, ajouter son SVG versionné dans un imageset, puis déclarer le couple identifiant/asset dans `MaterialIconCatalog` et son cas de test.

## Navigation des Paramètres — SETTINGS-01

Les Paramètres sont présentés depuis l’en-tête principal dans une feuille possédant une unique `NavigationStack`. Leur menu racine est une `List` native et contient cinq destinations réellement disponibles : Connexion, Entités, Navigation, Apparence et À propos. Les sous-pages sont poussées dans cette pile et utilisent le retour système ; Connexion n’ouvre plus de feuille ni de pile imbriquée.

`AppRouter` conserve séparément le chemin de navigation principal et l’état de présentation des Paramètres. Les préférences d’apparence continuent d’être détenues par l’unique `ThemeManager` du conteneur d’application. Les vues Connexion et Entités réutilisent directement les services A02/A03 existants : la navigation ne possède ni client réseau, ni stockage, ni logique de commande.

## Navigation dynamique — B02

`DashboardPageStore`, détenu une seule fois par `AppContainer`, constitue la source de vérité des pages. Son modèle `DashboardPage` possède un identifiant stable, un titre, une icône `DboardIcon`, un ordre, une visibilité et un type système ou personnalisé. Les six pages système sont toujours présentes ; Accueil est épinglée en tête et visible. Seules les pages personnalisées peuvent être renommées et supprimées.

Le stockage est un document JSON `Codable` versionné dans Application Support. Chaque mutation validée est écrite atomiquement avant de devenir observable. En cas de document corrompu ou de version inconnue, les valeurs initiales sont utilisables en mémoire mais le fichier est conservé intact ; son remplacement exige l’action de récupération explicite de l’utilisateur.

La racine utilise un `TabView` SwiftUI natif. Avec cinq pages visibles ou moins, elles sont toutes directes. Au-delà, les quatre premières restent directes et le cinquième onglet est une vraie destination « Plus » contenant les pages excédentaires dans une `NavigationStack`. Cette règle explicite rend le débordement stable et testable sur iPhone sans dépendre d’une personnalisation de barre spécifique à une taille d’écran. Chaque page directe possède sa pile ; la pile de « Plus » est séparée.

`AppRouter` conserve la sélection logique indépendamment de sa représentation directe ou excédentaire. Après masquage, suppression ou réorganisation, il recalcule la destination à partir du layout courant ; si la page active n’existe plus, il revient à Accueil. La feuille des Paramètres est orthogonale à cette sélection. Aucune couche de navigation ne crée de client Home Assistant ni n’altère sa configuration.

## Laboratoire visuel — B01-FIX

Le groupe de cartes de démonstration du Laboratoire utilise une `LazyVGrid` locale à deux colonnes flexibles. Cette composition est strictement illustrative et ne préfigure ni ne remplace le moteur de grille B03. Aux tailles Dynamic Type d’accessibilité, elle se replie en une colonne pour préserver la largeur utile, tandis que le `ScrollView` autorise l’augmentation naturelle de la hauteur.

Les petites démonstrations suivent une hiérarchie verticale stable — icône, titre, état — sans `Spacer` ni hauteur arbitraire. La carte large utilise `ViewThatFits` pour passer d’une disposition horizontale à une disposition verticale lorsque son contenu ne tient plus. Les vues réutilisent exclusivement les surfaces, états, icônes, couleurs sémantiques, matériaux et animations du Design System B01. Toutes les valeurs sont explicitement fictives et aucune commande Home Assistant n’est émise.

## Relief expérimental des cartes — SHADOWS-01

`DboardCardShadowStyle` définit trois variantes de profondeur : `diffuseGlass`, `pureGlass` et `raised`. Leurs paramètres sont centralisés dans `CardShadowTokens` et résolus selon le thème, Reduce Transparency et Increase Contrast. Ces tokens ne contiennent aucune dimension de mise en page : rayon de carte, padding, matériau et contenu restent communs aux variantes.

`CardSurface` accepte un style optionnel. L’absence de style conserve exactement l’ombre historique afin que les dashboards, les cartes B03 et le reste de l’application ne changent pas pendant l’expérimentation. Lorsqu’un style est fourni, une seule ombre extérieure et un reflet supérieur léger sont appliqués ; aucun second `glassEffect`, flou lourd ou effet animé n’est ajouté.

Le Laboratoire visuel détient localement le choix courant, initialisé à Diffuse Glass et non persisté. Il applique simultanément ce choix à quatre cartes fictives, puis présente la même carte avec les trois reliefs pour une comparaison directe. Cette surface ne modifie ni la configuration des dashboards ni les services Home Assistant.

## Grille des dashboards — B03

`DashboardLayoutEngine` est une valeur pure et indépendante de SwiftUI. Il reçoit une largeur disponible, un nombre de colonnes, des marges, un espacement, une hauteur d’unité et la séquence ordonnée des identifiants/formats. Sa sortie contient pour chaque carte la colonne, la ligne, les portées logiques et un cadre calculé en points. Les sept formats autorisés sont des cas typés de `DashboardCardSize` : `1×1`, `2×1`, `3×1`, `1×2`, `2×2`, `3×2` et `3×3`.

Le placement utilise un balayage monotone en ordre ligne puis colonne. Après avoir placé une carte dans la première zone libre compatible, la recherche suivante reprend après son origine et ne revient jamais à une origine antérieure. Cette stratégie laisse certains trous lorsqu’ils sont nécessaires, mais garantit que la compaction ne fait jamais passer visuellement une carte ultérieure avant une carte antérieure. Une table de cellules occupées interdit les chevauchements et les dépassements. Le résultat est déterministe pour des entrées identiques et aucune coordonnée n’est persistée.

`CardConfiguration` est versionnée et conserve un UUID, un type, un format, un titre et une icône facultatifs, des références d’entités et un petit dictionnaire d’options de présentation. `DashboardSection` possède un identifiant stable, un titre, un ordre, un état replié et sa séquence de cartes. Chaque `DashboardPage` contient ses sections et reçoit une section principale vide si aucune n’existe.

Le document de pages passe explicitement de la version B02 v1 à la version B03 v2. La migration décode l’ancien modèle, conserve intégralement les pages système et personnalisées, puis ajoute leur section principale vide avant une écriture atomique. Un fichier invalide ou d’une version inconnue suit toujours la récupération explicite de B02.

`DashboardGridView` traduit les cadres du moteur en vues SwiftUI, dans l’ordre source pour VoiceOver. Le rendu standard utilise trois colonnes logiques et augmente sa hauteur par défilement vertical. Aux tailles Dynamic Type d’accessibilité, une présentation linéaire pleine largeur remplace temporairement la géométrie physique à trois colonnes ; les formats logiques enregistrés ne changent pas. Les cartes `1×1` et `1×2` utilisent une présentation compacte. Les contenus sont bornés à leurs cadres pour qu’aucune vue intrinsèque ne recouvre une voisine.

La démonstration B03 est une destination de développement accessible depuis Accueil. Ses cartes et sections fictives sont détenues uniquement en mémoire et ne sont jamais injectées dans les configurations personnelles. Le futur mode édition modifiera l’ordre, le format ou la section dans les configurations, puis demandera simplement un nouveau calcul au moteur.

## Mode édition et sections — C01-A

`DashboardEditingSession`, détenue une seule fois par `AppContainer`, représente l’unique session d’édition active. Cet état d’interface est éphémère : il ne fait pas partie du document JSON, ne provoque aucune écriture à l’entrée ou à la sortie et est abandonné lors d’un changement de page. L’entrée est disponible par le bouton « Modifier », par une action d’accessibilité et par un appui long de 0,45 seconde sur une carte ; « Terminé » restaure les interactions sans enregistrer de nouveau document.

L’enveloppe visuelle des cartes applique une rotation d’au plus 0,8 degré après le calcul de leur cadre. Le moteur B03 et les styles de surface restent inchangés. Les phases varient selon l’identifiant stable de la carte. Avec Reduce Motion, l’oscillation disparaît mais le contour et le marqueur d’édition restent visibles. La même enveloppe neutralise les interactions du contenu en édition ; `DashboardEditingSession.performCardAction` constitue le point de garde central destiné aux futures cartes fonctionnelles, sans modification de `HACommandClient`.

`DashboardPageStore` demeure la seule source de vérité persistante. Il expose des mutations atomiques pour ajouter, renommer, replier, supprimer une section vide et réorganiser les sections. Les titres sont nettoyés, limités à 60 caractères et comparés sans casse pour guider contre les doublons. Chaque section conserve son identifiant, ses cartes et leurs formats ; une page garde toujours au moins une section. Une mutation sans changement n’écrit rien.

Les pages réelles rendent exclusivement leurs sections persistées, y compris lorsqu’elles sont vides. Les cartes B03 restent des fixtures en mémoire dans une surface d’essai explicitement non enregistrée. C01-A ne déplace, ne redimensionne et ne supprime aucune carte : ces opérations restent réservées à C01-B et C01-C.

## Déplacement des cartes — C01-B

`DashboardCardMovePlanner` est une fonction métier pure qui retire une carte de sa section source puis l’insère à un index final validé. Il ne connaît ni SwiftUI, ni coordonnées, ni stockage. `DashboardCardMoveController` conserve l’ordre original, la destination logique et les sections prévisualisées uniquement pendant le geste. Chaque changement de cible produit un nouvel ordre temporaire que `DashboardLayoutEngine` transforme en géométrie, sans écriture disque.

En mode édition, SwiftUI fournit le geste de drag & drop et son aperçu surélevé. L’entrée sur une carte cible signifie « avant cette carte » ; une zone explicite en fin de chaque section dépliée signifie « à la fin ». Une section vide accepte cette même cible. Les sections repliées doivent être dépliées avant de recevoir une carte, afin d’interdire les transferts invisibles. Une courte temporisation annulable distingue le passage entre deux cibles d’une sortie réelle de la zone et restaure l’ordre original lors d’une interruption.

Au dépôt, `DashboardPageStore.moveCard` recalcule le même plan depuis la configuration persistante et effectue au plus une écriture atomique. Un déplacement inchangé n’écrit rien. L’UUID, le type, le format, les entités et les options de présentation de la carte sont conservés. Les fixtures B03 utilisent le même plan en mémoire, sans toucher au store utilisateur.

Les cartes voisines suivent une animation spring de présentation ; Reduce Motion la désactive. La carte déplacée suspend son jiggle et emploie temporairement le relief `raised` de SHADOWS-01. Des actions VoiceOver permettent de déplacer avant, après, vers la section précédente ou suivante. Aux tailles Dynamic Type d’accessibilité, ces opérations restent disponibles sur la liste verticale B03.

L’autoscroll continu au bord n’est volontairement pas activé dans cette première version : l’utilisateur peut faire défiler le dashboard avant le geste, et les cibles visibles restent stables. Ce choix évite un timer permanent et les dépôts involontaires ; un autoscroll fiable pourra être ajouté séparément sans modifier le planificateur ni le store.

## Galerie de cartes — C02-A

`CardGalleryCatalog` décrit les douze entrées de la galerie indépendamment de SwiftUI : onze types produisent une `CardConfiguration`, tandis que « Section » appelle directement l’opération C01-A sur `DashboardSection`. Le catalogue centralise catégories, recherche locale, descriptions, icônes et formats par défaut. Les anciens libellés JSON `security`, `climate` et `custom` restent décodables vers leurs catégories actuelles sans changement de version du document.

La galerie est une feuille SwiftUI native avec recherche, catégories et aperçus explicitement fictifs. Une page à plusieurs sections demande la destination ; une page à section unique l’utilise directement. `DashboardPageStore.addCard` valide page, section, format et unicité de l’UUID, puis écrit atomiquement la carte en fin de section. Les références d’entités et options restent vides : sur le dashboard, la carte affiche un état de configuration manquante jusqu’aux lots C02-B/C03.

La galerie ne dépend d’aucun service Home Assistant et ne déclenche aucune commande. Les aperçus sont marqués uniquement dans leurs configurations éphémères ; ils ne sont jamais injectés dans le document utilisateur.

## Association des équipements — C02-B

La galerie C02-A propose deux entrées vers une logique commune : par type, puis entités compatibles, ou par équipement, puis types compatibles. Les deux parcours lisent exclusivement l’instantané local de `HAEntityStore`, demandent ensuite la section et appellent `DashboardPageStore.addConfiguredCard`. Une carte existante sans association, ou dont l’entité a disparu du catalogue, ouvre le même sélecteur et utilise `associateEntities` ; cette mutation ne change ni son UUID, ni sa section, ni sa position, ni son format.

`CardEntitySelectionPolicy` centralise domaines, cardinalités et cas numériques. Les cartes simples acceptent une entité ; Graphique et Résumé acceptent jusqu’à huit références avec le modèle actuel. Consommation et Production solaire restent limitées à une entité jusqu’à C03/D01 : la puissance et l’énergie sont distinguées par `device_class` et unité, tandis que l’orientation repose sur une identité explicite. Un capteur énergétique ambigu reste sélectionnable mais est signalé comme devant être confirmé, au lieu d’être classé automatiquement comme consommation ou production.

`HAEntitySearchIndex` normalise casse, accents et espaces, puis indexe nom convivial, `entity_id`, domaine, classes et unité. `HAEntityStore.metadataRevision` ne change que lors d’un ajout, retrait ou changement de ces métadonnées ; un simple nouvel état ne reconstruit donc pas l’index. Les états courants et la disponibilité restent lus depuis le dictionnaire observable au moment d’afficher les lignes. Les listes SwiftUI sont paresseuses et aucun appel réseau n’est déclenché par la recherche.

Les associations utilisent directement `CardConfiguration.entityIDs`, déjà présente dans le document v2 : aucune migration JSON n’est requise. Le store vérifie atomiquement page, section, carte, cardinalité, existence au catalogue et compatibilité avant d’écrire. Une entité `unknown` ou `unavailable` reste associable ; une référence devenue absente est conservée et présentée comme « Entité introuvable » jusqu’à son remplacement.

## Éditeur avancé des cartes — C03

Une carte sélectionnée en mode édition expose une commande discrète ouvrant `CardEditorView` dans une feuille native. `CardEditorDraft` copie la configuration complète à l’ouverture : titre, icône, associations, format et options évoluent uniquement dans ce brouillon et alimentent un `DemoCardView` local. Annuler détruit la copie sans mutation ; Enregistrer appelle une seule fois `DashboardPageStore.updateCard` et ne ferme la feuille qu’après succès.

La mutation atomique retrouve la page, la section et la carte existantes puis vérifie que l’UUID, le type et la version sont inchangés. Elle valide le titre nettoyé limité à 60 caractères, le format autorisé, les icônes du catalogue local, la cardinalité et la matrice C02-B, ainsi que les options booléennes connues. Une référence absente déjà enregistrée peut être conservée ou retirée, mais un nouvel identifiant absent est refusé. Si la carte a disparu pendant l’édition, l’opération échoue sans la recréer.

Les options générales sont stockées dans `presentationOptions` sous `showsTitle`, `showsIcon` et `showsDetails`. Leur absence vaut `true`, ce qui conserve le rendu des documents antérieurs sans migration de schéma. Le sélecteur d’icônes reste borné aux SF Symbols choisis par Dboard et aux quatre ressources MDI embarquées ; un ancien identifiant devenu inconnu est conservable et le Design System fournit son fallback.

Le format utilise directement `DashboardCardType.allowedSizes`. Les associations multiples peuvent être retirées et réordonnées dans le brouillon, et le sélecteur C02-B est réutilisé pour les ajouts ou remplacements. La sauvegarde ne stocke aucune coordonnée : B03 recalcule normalement la géométrie à partir du nouvel ordre logique et du format.

## Centre d’activité Glass Activity — NOTIF-01-A

`ActivityCenterStore`, détenu par l’unique `AppContainer`, agrège en mémoire des `ActivityItem` fortement typés et dédupliqués par `ActivityIdentifier`. Il fournit les compteurs actifs, le filtrage et un tri stable : alertes prioritaires, autres alertes, mises à jour puis agenda ; l’agenda seul est chronologique. Son état réel initial est « sources non connectées » et aucune fixture n’entre dans le conteneur d’application.

Une cloche sans badge ouvre depuis chaque en-tête une feuille native moyenne ou grande contenant un `NavigationStack`. Trois surfaces Glass servent de filtres visuels pour Alertes, Mises à jour et Agenda. Les détails sont poussés dans la même pile. Un élément devient consulté uniquement lorsque sa vue de détail apparaît ; consultation et résolution restent indépendantes. La lecture n’est pas encore persistée.

NOTIF-01-A ne dépend d’aucune API Home Assistant et ne crée aucune connexion. Les sources HA, le badge réel, la persistance des lectures et les préférences restent réservés à NOTIF-01-B/C.

## Sources Home Assistant du Centre d’activité — NOTIF-01-B

`HomeAssistantActivityCoordinator` réutilise exclusivement la session WebSocket A02 et observe les révisions ciblées de `HAEntityStore`. Trois adaptateurs indépendants publient des snapshots atomiques dans `ActivityCenterStore` : `persistent_notification/subscribe` pour les alertes, les entités `update.*` déjà synchronisées pour les mises à jour, et un `calendar/event/subscribe` par calendrier accessible pour une fenêtre locale glissante de sept jours.

Le routeur conserve l’identifiant de la commande d’abonnement et l’annulation utilise la commande officielle `unsubscribe_events` avec cet identifiant. Une déconnexion invalide les gestionnaires du routeur ; le coordinateur marque les snapshots comme non actualisés puis recrée les abonnements après la prochaine authentification. Les calendriers obsolètes et les anciennes fenêtres sont explicitement désabonnés. Une tâche ponctuelle jusqu’au prochain changement de jour et le retour au premier plan déplacent la fenêtre sans polling permanent.

Les notifications persistantes sont réduites selon `current`, `added`, `updated` et `removed`. Les mises à jour se fondent uniquement sur l’état HA `on`, sans comparer les versions. Les événements de calendrier utilisent leur UID et leur occurrence récurrente lorsqu’ils existent, sinon une clé déterministe calendrier/dates/titre. Chaque source possède son propre état ; son échec conserve les snapshots des autres sources et produit une indication non bloquante.

L’intégration est strictement en lecture seule : aucune installation, suppression de notification ou mutation de calendrier n’est exposée. Le badge et la persistance des lectures restent réservés à NOTIF-01-C.

## Cible à venir

- HAKit pourra être réévalué si son modèle de concurrence évolue.
- Le réseau sera isolé derrière une abstraction `HomeAssistantClient`.
- Le token sera conservé dans le Keychain.
- Les connexions locale et distante, le catalogue et les commandes typées sont pris en charge.
- Swift Charts servira à produire les graphiques.
- Les véritables cartes remplaceront progressivement `DemoCardView` sans modifier le moteur de placement.
- Les configurations seront sérialisées dans un JSON `Codable` versionné.
- Les cartes SwiftUI resteront strictement séparées de la couche réseau.

Les frontières, protocoles et dépendances concrètes seront introduits dans les lots concernés.
# Dboard Home (HOME-01)

L’onglet système Accueil utilise désormais `Features/HomeOverview`, indépendamment de
`DashboardGridView`. `HomeOverviewStore` agrège à la demande les états observables de
`HAEntityStore`; il ne crée ni cache permanent des entités, ni WebSocket, ni timer global.
Les transitions OFF → ON des capteurs de mouvement sélectionnent une association caméra
de manière déterministe et une tâche bornée restaure ensuite la caméra par défaut.

`HomeOverviewPreferencesStore` persiste un modèle Codable rétrocompatible dans une clé
`UserDefaults` dédiée. Il ne lit ni n’écrit le schéma des dashboards. L’ancienne page
Accueil demeure donc conservée dans `DashboardPageStore` pour restauration ultérieure.

Le composant caméra reste en lecture seule : aucune URL ou aucun token HA n’est construit.
En l’absence de pipeline média authentifié validé, l’interface affiche explicitement que
l’aperçu et le direct ne sont pas disponibles (raccordement prévu pour HOME-03).

## NOTIF-02 — État local et actions explicites

`ActivityCenterStore` reste l’unique agrégateur des snapshots NOTIF-01. Une persistance
locale dédiée conserve seulement l’identifiant stable, une empreinte SHA-256 de révision,
la date de consultation et le masquage. Aucun contenu complet de notification ni secret
n’est écrit. Une révision substantielle invalide naturellement l’ancien état local.

Les préférences d’affichage et de badge sont indépendantes. Le badge compte les activités
actives sélectionnées, même consultées, mais exclut les activités masquées, résolues et les
occurrences Agenda passées. Les actions `update.install` et
`persistent_notification.dismiss` passent par `HACommandClient`, après confirmation, sur
la connexion WebSocket existante.

## HOME-UI-02

Les surfaces dédiées de l’Accueil consomment directement les tokens globaux Diffuse Glass,
Pure Glass et Raised, avec une seule ombre et sans décoration latérale. Les groupes HA
peuvent être complétés ou filtrés par des listes explicites persistées dans
`HomeOverviewPreferences`; les doublons sont éliminés avant agrégation.

Les détails Lumières et Alarmo utilisent exclusivement `HACommandClient`. Alarmo n’expose
que Présence et Nuit selon `supported_features`; toute entité annonçant un format de code
reste en consultation seule, aucun code n’étant stocké par Dboard.
