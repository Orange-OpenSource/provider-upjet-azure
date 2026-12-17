# Test dual-cloud : provider-bleu-azure sur Azure classique ET cloud Bleu

Objectif : valider que le fork **provider-bleu-azure** (paquetages
`ghcr.io/orange-opensource/provider-bleu-*`) fonctionne à la fois sur un
cluster **Azure classique** (public) et sur un cluster du **cloud Bleu**
(sovcloud), sans modification de code.

## Principe

Le choix du cloud est fait par la variable d'environnement
`ARM_METADATA_HOSTNAME`, injectée dans le pod du provider par le
`DeploymentRuntimeConfig` `bleu-azure` (valeur `management.sovcloud-api.fr`).
La variable étant **globale au process**, elle ne peut pas varier d'un
`ProviderConfig` à l'autre : un déploiement de provider ne peut servir qu'un
seul cloud.

D'où le test en **deux déploiements sur deux clusters** :

| Cluster | `ARM_METADATA_HOSTNAME` | Cloud cible |
|---------|------------------------|-------------|
| cluster Azure classique | non défini | Azure public (découverte par défaut) |
| cluster Bleu | `management.sovcloud-api.fr` (via DRC `bleu-azure`) | Bleu / sovcloud |

> Pourquoi pas les deux sur le même cluster ? Crossplane interdit d'installer
> deux fois le même paquetage dans un même cluster (propriété des CRD par
> ProviderRevision — « cannot establish control of object ... is already
> controlled by ProviderRevision », cf. crossplane/crossplane#6761 et
> provider-upjet-aws#1452). Un seul déploiement par cluster s'impose donc,
> et le choix du cloud étant global au process, un cluster = un cloud.

## Paquetages testés

- `ghcr.io/orange-opensource/provider-bleu-family-azure:v2.6.0-bleu.3`
- `ghcr.io/orange-opensource/provider-bleu-azure-resources:v2.6.0-bleu.3`

Version alignée sur la flotte Bleu (`core/versions/bleu/values.yaml`).
Alternatives publiées : `v2.6.0-bleu.1`, `v2.8.0-bleu-1`.

La ressource de test est un `SubscriptionTemplateDeployment`
(groupe `resources.azure.m.upbound.io`, famille `resources`) qui crée un
ResourceGroup par template ARM : aucune dépendance à une ressource
préalable, coût nul, suppression propre.

## Prérequis

- Un cluster avec Crossplane (v2) installé, sur chaque côté.
- Credentials d'un service principal par cloud :
  - Azure classique : SP du tenant public, subscription de test.
  - Bleu : SP du tenant Bleu (`login.sovcloud-identity.fr`), subscription de
    test Bleu.
  - Le SP doit pouvoir créer des resource groups dans sa subscription
    (Contributor suffit).
- Cluster Bleu : accès réseau vers `management.sovcloud-api.fr` et
  `login.sovcloud-identity.fr` (vérifié d'office sur bl-dev/bl-ppr/bl-prod).

## Manifests

```
azure-classic/
  00-namespace.yaml
  11-provider-family.yaml     # Provider CR, SANS runtimeConfigRef => cloud public
  12-provider-resources.yaml
  20-providerconfig.yaml      # Secret (placeholders) + ProviderConfig
  30-subscription-templatedeployment.yaml   # claim : RG "dualcloud-classic-test"
bleu/
  00-namespace.yaml
  10-deploymentruntimeconfig.yaml  # DRC bleu-azure (ARM_METADATA_HOSTNAME)
  11-provider-family.yaml          # avec runtimeConfigRef: bleu-azure
  12-provider-resources.yaml
  20-providerconfig.yaml           # Secret (placeholders) + ProviderConfig aux endpoints sovcloud
  30-subscription-templatedeployment.yaml   # claim : RG "dualcloud-bleu-test"
```

Les fichiers `20-providerconfig.yaml` contiennent des **placeholders** :
remplacer `clientId` / `clientSecret` / `subscriptionId` / `tenantId` avant
apply. Ne jamais committer de credentials réels.

## Procédure

### Côté Azure classique (cluster dédié au test)

Les clusters Azure de la plateforme (az-dev, az-stg, ...) ont déjà les
providers **upstream** (`xpkg.upbound.io/upbound/provider-azure-*`) installés
par mcp-core : y installer le fork en parallèle est impossible (mêmes CRD).
Utiliser un cluster de test dédié (kind, AKS jetable...).

```bash
kubectl apply -f azure-classic/00-namespace.yaml
kubectl apply -f azure-classic/11-provider-family.yaml
kubectl apply -f azure-classic/12-provider-resources.yaml
# attendre que les deux Provider soient HEALTHY
kubectl apply -f azure-classic/20-providerconfig.yaml   # placeholders remplis
kubectl apply -f azure-classic/30-subscription-templatedeployment.yaml
```

### Côté Bleu

**Cas B1 — cluster déjà piloté par mcp-core (bl-dev, bl-ppr, bl-prod)** :
le fork y est déjà installé (familles, DRC `bleu-azure`, pull secret
`bleu-creds`). Ne PAS appliquer les manifests 10/11/12 (même paquetage déjà
présent => conflit). Seulement :

```bash
kubectl apply -f bleu/00-namespace.yaml
kubectl apply -f bleu/20-providerconfig.yaml   # placeholders remplis
kubectl apply -f bleu/30-subscription-templatedeployment.yaml
```

**Cas B2 — cluster Bleu frais** : tout appliquer, en créant au préalable le
pull secret `bleu-creds` (dockerconfigjson ghcr.io) référencé par les
Provider CR :

```bash
kubectl apply -f bleu/10-deploymentruntimeconfig.yaml
kubectl apply -f bleu/00-namespace.yaml
kubectl apply -f bleu/11-provider-family.yaml
kubectl apply -f bleu/12-provider-resources.yaml
kubectl apply -f bleu/20-providerconfig.yaml
kubectl apply -f bleu/30-subscription-templatedeployment.yaml
```

## Vérification

1. Providers sains :

   ```bash
   kubectl get providers.pkg,providerrevisions.pkg
   # INSTALLED=True et HEALTHY=True partout
   ```

2. Claim prêt :

   ```bash
   kubectl get managed -n dual-cloud-test
   # SYNCED=True READY=True, EXTERNAL-NAME renseigné
   kubectl describe subscriptiontemplatedeployment.dual-cloud-test -n dual-cloud-test
   ```

3. Le bon endpoint est contacté — dans les logs du pod provider
   (nom préfixé `provider-` dans `crossplane-system`) :

   ```bash
   # cluster Bleu : les appels ARM doivent viser management.sovcloud-api.fr
   kubectl logs -n crossplane-system deploy/<provider-resources> --tail=200 | grep -io "management[a-z.-]*"
   # cluster classique : rien lié à sovcloud, endpoints management.azure.com
   ```

4. Le ResourceGroup existe dans le bon cloud :

   ```bash
   # Azure classique
   az group show -n dualcloud-classic-test --query "{name:name,loc:location}"
   # Bleu (avec az configuré sur le cloud Bleu)
   az group show -n dualcloud-bleu-test --query "{name:name,loc:location}"
   ```

5. Contrôle négatif : le provider classique ne doit JAMAIS contacter
   `management.sovcloud-api.fr`, et le provider Bleu ne doit pas contacter
   `management.azure.com` (hors découverte). Les logs du point 3 le prouvent.

## Nettoyage

```bash
kubectl delete -f <côté>/30-subscription-templatedeployment.yaml  # supprime le RG
kubectl delete -f <côté>/20-providerconfig.yaml
# cluster frais uniquement :
kubectl delete -f <côté>/12-provider-resources.yaml
kubectl delete -f <côté>/11-provider-family.yaml
kubectl delete -f <côté>/00-namespace.yaml
kubectl delete -f <côté>/10-deploymentruntimeconfig.yaml   # côté Bleu
```

## Notes

- Noms de ResourceGroup : `dualcloud-classic-test` / `dualcloud-bleu-test` —
  unicité globale exigée par Azure (et par Bleu) : suffixer si déjà pris.
- Localisations : `westeurope` (classique), `bleufrancecentral` (Bleu).
- Ce test valide aussi implicitement le fork sur Azure public : les clusters
  Azure de la plateforme utilisent aujourd'hui les paquetages upstream
  `upbound/provider-azure-*` ; un fork qui se comporte à l'identique sur le
  cloud public est un prérequis pour unificariser les paquetages.
