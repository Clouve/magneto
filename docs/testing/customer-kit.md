# Testing the Customer Kit (bundles/crm-kit)

`bundles/crm-kit/README.md` says how the link between LimeSurvey and SuiteCRM works, what it needs from each side and what
breaks it. Build both apps first, or pass `--image NAME=REF`. Needs Docker; the test's header lists every check.

```bash
bash tests/crm-kit.test.sh                  # a new kit on new disks, with the manifest's own settings. About 3 minutes with the images built
bash tests/crm-kit.test.sh --upgrade-from   # an old kit (LimeSurvey 6.16.1, SuiteCRM 8.9.1), then the new images on copies of its volumes. About 10 minutes
bash tests/new-disk-start.test.sh crm-kit   # the bundle as a cluster starts it
```

The test also compares the manifest with the one before LimeSurvey 7: only the versions, the descriptions, `x-clouve-agent`,
the link's settings and the databases' `x-clouve-database-password` may differ.

From 5.0.3 LimeSurvey holds nothing of SuiteCRM's admin or database: the link has its own SuiteCRM user and OAuth2 client, the
records are that user's, and no token of the link stays behind.

## Apache's KeepAliveTimeout, measured

Not a test. It prints the numbers that choose the value, on a kit that `crm-kit.test.sh --keep new` left up, through Traefik set
up as the clusters' is (it drops a connection to the app after 4 s of quiet). It exits 1 when a measurement didn't run.

```bash
bash tests/kit-keepalive-measure.sh --prefix <kit prefix> [--slices N] [--minutes M] [--streams S] [--no-race] [limesurvey|suitecrm]...
```
