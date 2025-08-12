#!/bin/bash

# Exit on any error
set -e

# --- Configuration ---
# You can change these values
RESOURCE_GROUP="sonarqube-rg"
LOCATION="eastus"
POSTGRES_SERVER_NAME="sonarqube-postgres-server-$RANDOM"
POSTGRES_ADMIN_USER="sonaradmin"
POSTGRES_ADMIN_PASSWORD="yourStrongPassword123!" # Please change this!
POSTGRES_DB_NAME="sonar"
STORAGE_ACCOUNT_NAME="sonarqubestorage$RANDOM"
CONTAINER_APP_ENV="sonarqube-env"
CONTAINER_APP_NAME="sonarqube"
SONARQUBE_IMAGE="sonarqube:community"

# --- 1. Login and Set Subscription ---
echo "Logging in to Azure..."
az login
# If you have multiple subscriptions, uncomment and set the correct one
# az account set --subscription "Your-Subscription-Name-or-ID"

echo "Creating resource group '$RESOURCE_GROUP' in '$LOCATION'..."
az group create --name "$RESOURCE_GROUP" --location "$LOCATION"

# --- 2. Create Azure Database for PostgreSQL ---
echo "Creating PostgreSQL server '$POSTGRES_SERVER_NAME'..."
az postgres flexible-server create \
  --name "$POSTGRES_SERVER_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --location "$LOCATION" \
  --admin-user "$POSTGRES_ADMIN_USER" \
  --admin-password "$POSTGRES_ADMIN_PASSWORD" \
  --sku-name Standard_B1ms \
  --tier Burstable \
  --public-access 0.0.0.0 \
  --storage-size 32 \
  --version 12

echo "Creating database '$POSTGRES_DB_NAME'..."
az postgres flexible-server db create \
  --resource-group "$RESOURCE_GROUP" \
  --server-name "$POSTGRES_SERVER_NAME" \
  --database-name "$POSTGRES_DB_NAME"

POSTGRES_HOST="$POSTGRES_SERVER_NAME.postgres.database.azure.com"

# --- 3. Create Azure Storage ---
echo "Creating storage account '$STORAGE_ACCOUNT_NAME'..."
az storage account create \
  --name "$STORAGE_ACCOUNT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --location "$LOCATION" \
  --sku Standard_LRS \
  --kind StorageV2

STORAGE_ACCOUNT_KEY=$(az storage account keys list -g "$RESOURCE_GROUP" -n "$STORAGE_ACCOUNT_NAME" --query '[0].value' -o tsv)

echo "Creating file shares..."
az storage share create --name "sonarqube-data" --account-name "$STORAGE_ACCOUNT_NAME" --account-key "$STORAGE_ACCOUNT_KEY"
az storage share create --name "sonarqube-extensions" --account-name "$STORAGE_ACCOUNT_NAME" --account-key "$STORAGE_ACCOUNT_KEY"
az storage share create --name "sonarqube-logs" --account-name "$STORAGE_ACCOUNT_NAME" --account-key "$STORAGE_ACCOUNT_KEY"

# --- 4. Deploy to Azure Container Apps ---
echo "Creating Container App environment '$CONTAINER_APP_ENV'..."
az containerapp env create \
  --name "$CONTAINER_A_ENV" \
  --resource-group "$RESOURCE_GROUP" \
  --location "$LOCATION"

echo "Linking storage to the environment..."
az containerapp env storage set \
  --name "$CONTAINER_APP_ENV" \
  --resource-group "$RESOURCE_GROUP" \
  --storage-name "sonarqube-storage" \
  --azure-file-account-name "$STORAGE_ACCOUNT_NAME" \
  --azure-file-account-key "$STORAGE_ACCOUNT_KEY" \
  --azure-file-share-name "sonarqube-data" \
  --access-mode ReadWrite

# This is a workaround as 'az containerapp compose create' doesn't support all options.
# We create a simple app first, then update it.
echo "Creating SonarQube container app '$CONTAINER_APP_NAME'..."
az containerapp create \
    --name "$CONTAINER_APP_NAME" \
    --resource-group "$RESOURCE_GROUP" \
    --environment "$CONTAINER_APP_ENV" \
    --image "$SONARQUBE_IMAGE" \
    --target-port 9000 \
    --ingress external \
    --min-replicas 1 \
    --max-replicas 1 \
    --cpu 1.0 \
    --memory 2.0Gi \
    --secrets "sonar-jdbc-password=$POSTGRES_ADMIN_PASSWORD" \
    --environment-variables "SONAR_JDBC_URL=jdbc:postgresql://$POSTGRES_HOST:5432/$POSTGRES_DB_NAME" \
                         "SONAR_JDBC_USERNAME=$POSTGRES_ADMIN_USER" \
                         "SONAR_JDBC_PASSWORD=secretref:sonar-jdbc-password"

echo "Updating container app with volume mounts..."
az containerapp update \
  --name "$CONTAINER_APP_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --set "properties.template.volumes=[ \
    { \
      \"name\": \"sonarqube-data-volume\", \
      \"storageType\": \"AzureFile\", \
      \"storageName\": \"sonarqube-storage\" \
    }, \
    { \
      \"name\": \"sonarqube-extensions-volume\", \
      \"storageType\": \"AzureFile\", \
      \"storageName\": \"sonarqube-storage\" \
    }, \
    { \
      \"name\": \"sonarqube-logs-volume\", \
      \"storageType\": \"AzureFile\", \
      \"storageName\": \"sonarqube-storage\" \
    } \
  ]" \
  --set "properties.template.containers[0].volumeMounts=[ \
    { \
      \"mountPath\": \"/opt/sonarqube/data\", \
      \"volumeName\": \"sonarqube-data-volume\" \
    }, \
    { \
      \"mountPath\": \"/opt/sonarqube/extensions\", \
      \"volumeName\": \"sonarqube-extensions-volume\" \
    }, \
    { \
      \"mountPath\": \"/opt/sonarqube/logs\", \
      \"volumeName\": \"sonarqube-logs-volume\" \
    } \
  ]"

echo "Deployment finished."
echo "You can access your SonarQube instance at the URL provided by the 'az containerapp show' command:"
az containerapp show -g "$RESOURCE_GROUP" -n "$CONTAINER_APP_NAME" --query "properties.configuration.ingress.fqdn" -o tsv
 
