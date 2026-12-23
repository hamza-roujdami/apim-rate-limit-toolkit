"""LAB ONLY. Plays an external app. Calls two APIs through APIM every few minutes.

app-a sends only its subscription key. app-b sends its key and a Microsoft Entra token.
"""

import os
import time
import urllib.error
import urllib.request

APIM = os.environ["APIM_URL"]
APP_ID = os.environ.get("ENTRA_APP_ID")  # only app-b has one

if APP_ID:
    from azure.identity import ClientAssertionCredential, ManagedIdentityCredential

    # app-b's Entra app trusts this managed identity, so there is no password or certificate to store.
    identity = ManagedIdentityCredential(client_id=os.environ["IDENTITY_CLIENT_ID"])
    entra = ClientAssertionCredential(
        os.environ["TENANT_ID"], APP_ID, lambda: identity.get_token("api://AzureADTokenExchange/.default").token
    )


def call(path):
    headers = {"Ocp-Apim-Subscription-Key": os.environ["APIM_KEY"]}
    if APP_ID:
        headers["Authorization"] = f"Bearer {entra.get_token(os.environ['TOKEN_AUDIENCE'] + '/.default').token}"
    try:
        with urllib.request.urlopen(urllib.request.Request(f"{APIM}/{path}", headers=headers), timeout=30) as response:
            return response.status
    except urllib.error.HTTPError as error:
        return error.code


while True:
    for path in ("reports-api/get-report", "orders-api/list-orders"):
        try:
            print(path, call(path), flush=True)
        except Exception as error:  # keep running, and show why in the logs
            print("error:", type(error).__name__, str(error)[:300], flush=True)
    time.sleep(int(os.environ["INTERVAL_SECONDS"]))
